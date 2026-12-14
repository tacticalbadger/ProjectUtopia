//! Alliance: the connection between two copies of Utopia, a prime and a
//! worker. The worker listens; the prime calls. Each copy has a key of its
//! own, and every connection is encrypted with each end proving its key.
//!
//! ```text
//! Frame       2-byte big-endian length, then that many bytes.
//! Handshake   Noise_XX_25519_ChaChaPoly_BLAKE2s, prologue "utopia-alliance/1",
//!             the prime initiates, payloads empty. h = the handshake hash.
//! After it    one frame = one Noise transport message = one JSON value,
//!             at most 60000 bytes of JSON text.
//! Known peer  each side sends {"hello": H} and expects the same; then allied.
//! Forming     P→W {"form":"commit","commit":hex(SHA-256(Np)),"hello":H}   Np: 32 random bytes
//!             W→P {"form":"nonce","nonce":hex(Nw),"hello":H}              Nw: 32 random bytes
//!             P→W {"form":"reveal","nonce":hex(Np)}      W checks the commitment, else closes
//!             code = (first 4 bytes of SHA-256(h ‖ Np ‖ Nw), big-endian) mod 1000000,
//!                    six digits with leading zeros. Both show it.
//!             W→P {"form":"allowed"} → allied;  {"form":"refused"} → closed.
//! ```
//!
//! The six digits are what the owner compares on the two screens. The prime
//! commits to its number before it sees the worker's, so somebody in the
//! middle cannot try numbers until the two codes agree.
//!
//! What happens to a link is reported through the core's event sink:
//!   {"kind":"alliance","link":7,"event":"code","code":"042917","key":"…","hello":{…}}
//!   {"kind":"alliance","link":7,"event":"allied","key":"…","hello":{…}}
//!   {"kind":"alliance","link":7,"event":"refused","reason":"refused"}     (prime)
//!   {"kind":"alliance","link":7,"event":"gone"}                           (worker)
//! Once allied, the link is session 7: `rpc.send` and `rpc.stop` serve it,
//! and its messages and its end arrive as any session's do.

use crate::ffi::{arg_bool, arg_str, arg_u64, CallResult};
use crate::rpc;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use snow::{Builder, HandshakeState, TransportState};
use std::collections::HashMap;
use std::io::{self, Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream, ToSocketAddrs};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex, OnceLock};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

const PATTERN: &str = "Noise_XX_25519_ChaChaPoly_BLAKE2s";
const PROLOGUE: &[u8] = b"utopia-alliance/1";
/// The most a frame can hold, which is also the most Noise seals at once.
const MAX_FRAME: usize = 65_535;
/// The most JSON text one message may be.
const MAX_JSON: usize = 60_000;
/// How long `connect` tries before it says the worker is not reachable.
const REACH: Duration = Duration::from_secs(5);
/// How often a listener looks whether it has been told to stop.
const POLL: Duration = Duration::from_millis(100);

// ---------------------------------------------------------------- small parts

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn unhex(text: &str) -> Option<Vec<u8>> {
    if text.len() % 2 != 0 || !text.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    (0..text.len()).step_by(2).map(|i| u8::from_str_radix(&text[i..i + 2], 16).ok()).collect()
}

/// A key or a nonce: 32 bytes written as 64 hex digits.
fn unhex32(text: &str) -> Option<Vec<u8>> {
    unhex(text).filter(|bytes| bytes.len() == 32)
}

fn sha256(bytes: &[u8]) -> Vec<u8> {
    Sha256::digest(bytes).to_vec()
}

fn random() -> Option<[u8; 32]> {
    let mut bytes = [0u8; 32];
    getrandom::fill(&mut bytes).ok()?;
    Some(bytes)
}

/// The six digits both screens show for one request.
fn code(hash: &[u8], prime_nonce: &[u8], worker_nonce: &[u8]) -> String {
    let mut all = Sha256::new();
    all.update(hash);
    all.update(prime_nonce);
    all.update(worker_nonce);
    let digest = all.finalize();
    let number = u32::from_be_bytes([digest[0], digest[1], digest[2], digest[3]]) % 1_000_000;
    format!("{number:06}")
}

fn commitment_holds(commitment: &[u8], revealed: &[u8]) -> bool {
    sha256(revealed) == commitment
}

fn write_frame(to: &mut impl Write, bytes: &[u8]) -> io::Result<()> {
    let length = u16::try_from(bytes.len()).map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "too large for a frame"))?;
    let mut frame = Vec::with_capacity(2 + bytes.len());
    frame.extend_from_slice(&length.to_be_bytes());
    frame.extend_from_slice(bytes);
    to.write_all(&frame)
}

fn read_frame(from: &mut impl Read, most: usize) -> io::Result<Vec<u8>> {
    let mut length = [0u8; 2];
    from.read_exact(&mut length)?;
    let length = u16::from_be_bytes(length) as usize;
    if length > most {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "too large a frame"));
    }
    let mut bytes = vec![0u8; length];
    from.read_exact(&mut bytes)?;
    Ok(bytes)
}

fn noise(private: &[u8]) -> Result<Builder<'_>, snow::Error> {
    Builder::new(PATTERN.parse()?).local_private_key(private)?.prologue(PROLOGUE)
}

/// What the other side says of itself, which must be a JSON object.
fn greeting(message: &Value) -> Option<Value> {
    message.get("hello").filter(|hello| hello.is_object()).cloned()
}

fn event(link: u64, name: &str, mut more: Value) {
    more["kind"] = json!("alliance");
    more["link"] = json!(link);
    more["event"] = json!(name);
    rpc::emit(more);
}

// ---------------------------------------------------------------------- links

enum Signal {
    /// The owner's answer to a request, on the worker.
    Allow(bool),
    /// A message from the other side.
    Peer(Value),
    /// The connection ended.
    Lost,
}

/// One connection between two copies, from its first byte to its end.
struct Link {
    id: u64,
    socket: TcpStream,
    signals: Mutex<Sender<Signal>>,
    /// Whether its code is on show and an answer is wanted.
    asking: AtomicBool,
    /// Whether this side ended it, so that no event blames the other side.
    closed: AtomicBool,
    /// The listener it came in through, on a worker.
    home: Option<Arc<Home>>,
}

fn links() -> &'static Mutex<HashMap<u64, Arc<Link>>> {
    static STORE: OnceLock<Mutex<HashMap<u64, Arc<Link>>>> = OnceLock::new();
    STORE.get_or_init(|| Mutex::new(HashMap::new()))
}

fn new_link(stream: &TcpStream, home: Option<Arc<Home>>) -> io::Result<(Arc<Link>, Receiver<Signal>)> {
    let (signals, inbox) = channel();
    let link = Arc::new(Link {
        id: rpc::next_id(),
        socket: stream.try_clone()?,
        signals: Mutex::new(signals),
        asking: AtomicBool::new(false),
        closed: AtomicBool::new(false),
        home,
    });
    links().lock().unwrap().insert(link.id, link.clone());
    Ok((link, inbox))
}

/// Ends a link from this side. Whatever its thread is waiting for fails.
fn end(link: &Link) {
    link.closed.store(true, Ordering::SeqCst);
    let _ = link.socket.shutdown(Shutdown::Both);
}

/// How a link's thread finished.
enum Over {
    /// It was allied, and its end has been reported as a session's is.
    Done,
    /// It never got as far as a code. Nothing to report.
    Quiet,
    /// This side refused; the answer is still on its way out.
    Answered,
    /// The prime was turned away, or lost the worker, before being allied.
    Refused(&'static str),
    /// A request that was on show at the worker went away.
    Gone,
}

fn finish(link: &Link, over: Over) {
    links().lock().unwrap().remove(&link.id);
    link.asking.store(false, Ordering::SeqCst);
    if !matches!(over, Over::Answered) {
        let _ = link.socket.shutdown(Shutdown::Both);
    }
    if link.closed.load(Ordering::SeqCst) {
        return;
    }
    match over {
        Over::Refused(reason) => event(link.id, "refused", json!({ "reason": reason })),
        Over::Gone => event(link.id, "gone", json!({})),
        Over::Done | Over::Quiet | Over::Answered => {}
    }
}

/// A connection after its handshake, while one thread still reads and writes it.
struct Secure {
    stream: TcpStream,
    noise: TransportState,
}

impl Secure {
    fn say(&mut self, message: &Value) -> Option<()> {
        let text = message.to_string();
        let mut sealed = vec![0u8; text.len() + 64];
        let length = self.noise.write_message(text.as_bytes(), &mut sealed).ok()?;
        write_frame(&mut self.stream, &sealed[..length]).ok()
    }

    fn hear(&mut self) -> Option<Value> {
        let sealed = read_frame(&mut self.stream, MAX_FRAME).ok()?;
        let mut plain = vec![0u8; sealed.len()];
        let length = self.noise.read_message(&sealed, &mut plain).ok()?;
        serde_json::from_slice(&plain[..length]).ok()
    }
}

struct Shaken {
    secure: Secure,
    /// The other side's public key, which the handshake has made it prove.
    key: Vec<u8>,
    hash: Vec<u8>,
}

fn shaken(stream: TcpStream, state: HandshakeState) -> Option<Shaken> {
    let key = state.get_remote_static()?.to_vec();
    let hash = state.get_handshake_hash().to_vec();
    Some(Shaken { secure: Secure { stream, noise: state.into_transport_mode().ok()? }, key, hash })
}

fn shake_as_prime(mut stream: TcpStream, private: &[u8]) -> Option<Shaken> {
    let mut state = noise(private).ok()?.build_initiator().ok()?;
    let mut scratch = [0u8; 1024];
    let length = state.write_message(&[], &mut scratch).ok()?;
    write_frame(&mut stream, &scratch[..length]).ok()?;
    let second = read_frame(&mut stream, MAX_FRAME).ok()?;
    state.read_message(&second, &mut scratch).ok()?;
    let length = state.write_message(&[], &mut scratch).ok()?;
    write_frame(&mut stream, &scratch[..length]).ok()?;
    shaken(stream, state)
}

fn shake_as_worker(mut stream: TcpStream, private: &[u8]) -> Option<Shaken> {
    let mut state = noise(private).ok()?.build_responder().ok()?;
    let mut scratch = [0u8; 1024];
    let first = read_frame(&mut stream, MAX_FRAME).ok()?;
    state.read_message(&first, &mut scratch).ok()?;
    let length = state.write_message(&[], &mut scratch).ok()?;
    write_frame(&mut stream, &scratch[..length]).ok()?;
    let third = read_frame(&mut stream, MAX_FRAME).ok()?;
    state.read_message(&third, &mut scratch).ok()?;
    shaken(stream, state)
}

/// Hands the connection to two threads of its own: one opens what arrives and
/// passes it to the link's thread, one seals and sends what is queued here.
/// When the queue's last sender is dropped, what is queued still goes out and
/// then the connection is closed.
fn carry(secure: Secure, link: &Link) -> Option<Sender<Vec<u8>>> {
    let Secure { stream, noise } = secure;
    let mut incoming = stream.try_clone().ok()?;
    let mut outgoing = stream;
    let noise = Arc::new(Mutex::new(noise));
    let opener = noise.clone();
    let to = link.signals.lock().unwrap().clone();
    thread::spawn(move || {
        let mut plain = vec![0u8; MAX_FRAME];
        loop {
            let Ok(sealed) = read_frame(&mut incoming, MAX_FRAME) else { break };
            let Ok(length) = opener.lock().unwrap().read_message(&sealed, &mut plain) else { break };
            let Ok(message) = serde_json::from_slice::<Value>(&plain[..length]) else { break };
            if to.send(Signal::Peer(message)).is_err() {
                break;
            }
        }
        let _ = incoming.shutdown(Shutdown::Both);
        let _ = to.send(Signal::Lost);
    });
    let (out, queue) = channel::<Vec<u8>>();
    thread::spawn(move || {
        let mut sealed = vec![0u8; MAX_FRAME];
        for text in queue {
            let Ok(length) = noise.lock().unwrap().write_message(&text, &mut sealed) else { break };
            if write_frame(&mut outgoing, &sealed[..length]).is_err() {
                break;
            }
        }
        let _ = outgoing.shutdown(Shutdown::Both);
    });
    Some(out)
}

/// The link is allied: from here it is a session like any other, until it ends.
fn allied(link: &Arc<Link>, out: Sender<Vec<u8>>, inbox: &Receiver<Signal>, key: &[u8], hello: Value) -> Over {
    let id = link.id;
    let closer = link.clone();
    rpc::adopt(
        id,
        Box::new(move |message| {
            let text = message.to_string();
            if text.len() > MAX_JSON {
                return Err(format!("that message is too large to send to the other machine ({} bytes)", text.len()));
            }
            out.send(text.into_bytes()).map_err(|_| "that session has ended".to_string())
        }),
        Box::new(move || end(&closer)),
    );
    event(id, "allied", json!({"key": hex(key), "hello": hello}));
    for signal in inbox.iter() {
        match signal {
            Signal::Peer(message) => rpc::deliver(id, message),
            Signal::Lost => break,
            Signal::Allow(_) => {}
        }
    }
    rpc::ended(id);
    Over::Done
}

// ------------------------------------------------------------------ the prime

/// The prime's side of one link, on the link's own thread.
fn ask(link: &Arc<Link>, stream: TcpStream, inbox: &Receiver<Signal>, private: &[u8], hello: &Value, known: bool) -> Over {
    const CLOSED: Over = Over::Refused("closed");
    let Some(Shaken { mut secure, key, hash }) = shake_as_prime(stream, private) else { return CLOSED };
    if known {
        if secure.say(&json!({ "hello": hello })).is_none() {
            return CLOSED;
        }
        let Some(theirs) = secure.hear().as_ref().and_then(greeting) else { return CLOSED };
        let Some(out) = carry(secure, link) else { return CLOSED };
        return allied(link, out, inbox, &key, theirs);
    }
    let Some(mine) = random() else { return CLOSED };
    if secure.say(&json!({"form": "commit", "commit": hex(&sha256(&mine)), "hello": hello})).is_none() {
        return CLOSED;
    }
    let Some(reply) = secure.hear() else { return CLOSED };
    if reply["form"] != "nonce" {
        return CLOSED;
    }
    let (Some(theirs), Some(nonce)) = (greeting(&reply), reply["nonce"].as_str().and_then(unhex32)) else { return CLOSED };
    if secure.say(&json!({"form": "reveal", "nonce": hex(&mine)})).is_none() {
        return CLOSED;
    }
    event(link.id, "code", json!({"code": code(&hash, &mine, &nonce), "key": hex(&key), "hello": theirs}));
    let Some(out) = carry(secure, link) else { return CLOSED };
    loop {
        match inbox.recv() {
            Ok(Signal::Peer(message)) if message["form"] == "allowed" => return allied(link, out, inbox, &key, theirs),
            Ok(Signal::Peer(message)) if message["form"] == "refused" => return Over::Refused("refused"),
            Ok(Signal::Allow(_)) => {}
            _ => return CLOSED,
        }
    }
}

/// Finds the worker and connects to it, in `REACH` at the most.
fn reach(host: &str, port: u16) -> Result<TcpStream, String> {
    let until = Instant::now() + REACH;
    // Looking a name up has no time limit of its own, so it gets a thread.
    let (found, wait) = channel();
    let name = host.to_string();
    thread::spawn(move || {
        let _ = found.send((name.as_str(), port).to_socket_addrs().map(|all| all.collect::<Vec<_>>()));
    });
    let addresses = match wait.recv_timeout(REACH) {
        Ok(Ok(addresses)) => addresses,
        Ok(Err(e)) => return Err(format!("{host} could not be found: {e}")),
        Err(_) => return Err(format!("{host} could not be found in time")),
    };
    let mut last = "it has no address this copy can call".to_string();
    // A worker listens on IPv4 only.
    for address in addresses.iter().filter(|address| address.is_ipv4()) {
        let left = until.saturating_duration_since(Instant::now());
        if left.is_zero() {
            break;
        }
        match TcpStream::connect_timeout(address, left) {
            Ok(stream) => return Ok(stream),
            Err(e) => last = e.to_string(),
        }
    }
    Err(format!("{host}:{port} could not be reached: {last}"))
}

// ----------------------------------------------------------------- the worker

/// What a listener's links share.
struct Home {
    private: Vec<u8>,
    hello: Value,
    /// The prime this worker is allied to. Set when the owner allows one.
    prime: Mutex<Option<Vec<u8>>>,
}

pub(crate) struct Listener {
    pub(crate) port: u16,
    stop: AtomicBool,
    thread: Mutex<Option<JoinHandle<()>>>,
    home: Arc<Home>,
}

/// The worker's side of one link, on the link's own thread.
fn answer(link: &Arc<Link>, stream: TcpStream, inbox: &Receiver<Signal>, home: &Home) -> Over {
    let Some(Shaken { mut secure, key, hash }) = shake_as_worker(stream, &home.private) else { return Over::Quiet };
    let Some(opening) = secure.hear() else { return Over::Quiet };
    if home.prime.lock().unwrap().is_some() {
        let Some(theirs) = greeting(&opening).filter(|_| opening.get("form").is_none()) else { return Over::Quiet };
        if secure.say(&json!({ "hello": home.hello })).is_none() {
            return Over::Quiet;
        }
        let Some(out) = carry(secure, link) else { return Over::Quiet };
        return allied(link, out, inbox, &key, theirs);
    }
    if opening["form"] != "commit" {
        return Over::Quiet;
    }
    let (Some(theirs), Some(commitment)) = (greeting(&opening), opening["commit"].as_str().and_then(unhex32)) else {
        return Over::Quiet;
    };
    let Some(mine) = random() else { return Over::Quiet };
    if secure.say(&json!({"form": "nonce", "nonce": hex(&mine), "hello": home.hello})).is_none() {
        return Over::Quiet;
    }
    let Some(reveal) = secure.hear().filter(|message| message["form"] == "reveal") else { return Over::Quiet };
    let Some(revealed) = reveal["nonce"].as_str().and_then(unhex32) else { return Over::Quiet };
    if !commitment_holds(&commitment, &revealed) {
        return Over::Quiet;
    }
    link.asking.store(true, Ordering::SeqCst);
    event(link.id, "code", json!({"code": code(&hash, &revealed, &mine), "key": hex(&key), "hello": theirs}));
    let Some(out) = carry(secure, link) else { return Over::Gone };
    let answer = inbox.recv();
    link.asking.store(false, Ordering::SeqCst);
    match answer {
        Ok(Signal::Allow(true)) => {
            if out.send(json!({"form": "allowed"}).to_string().into_bytes()).is_err() {
                return Over::Gone;
            }
            *home.prime.lock().unwrap() = Some(key.clone());
            allied(link, out, inbox, &key, theirs)
        }
        Ok(Signal::Allow(false)) => {
            let _ = out.send(json!({"form": "refused"}).to_string().into_bytes());
            Over::Answered
        }
        // The prime gave up, or said something it should not have.
        _ => Over::Gone,
    }
}

fn receive(stream: TcpStream, home: &Arc<Home>) {
    // On some systems a connection takes after the socket it came in on,
    // which does not wait.
    if stream.set_nonblocking(false).is_err() {
        return;
    }
    let _ = stream.set_nodelay(true);
    let Ok((link, inbox)) = new_link(&stream, Some(home.clone())) else { return };
    let home = home.clone();
    thread::spawn(move || {
        let over = answer(&link, stream, &inbox, &home);
        finish(&link, over);
    });
}

/// Opens the port and answers whoever calls, until `shut`.
pub(crate) fn open(port: u16, private: Vec<u8>, hello: Value, prime: Option<Vec<u8>>) -> Result<Arc<Listener>, String> {
    let socket = TcpListener::bind(("0.0.0.0", port)).map_err(|e| format!("port {port} could not be opened: {e}"))?;
    let port = socket.local_addr().map_err(|e| e.to_string())?.port();
    socket.set_nonblocking(true).map_err(|e| e.to_string())?;
    let listener = Arc::new(Listener {
        port,
        stop: AtomicBool::new(false),
        thread: Mutex::new(None),
        home: Arc::new(Home { private, hello, prime: Mutex::new(prime) }),
    });
    let me = listener.clone();
    let accepting = thread::spawn(move || {
        while !me.stop.load(Ordering::SeqCst) {
            match socket.accept() {
                Ok((stream, _)) => receive(stream, &me.home),
                Err(_) => thread::sleep(POLL),
            }
        }
        // The socket is dropped here, which closes the port.
    });
    *listener.thread.lock().unwrap() = Some(accepting);
    Ok(listener)
}

/// Closes the port, and every link that came in through it.
pub(crate) fn shut(listener: &Listener) {
    listener.stop.store(true, Ordering::SeqCst);
    let accepting = listener.thread.lock().unwrap().take();
    if let Some(accepting) = accepting {
        let _ = accepting.join();
    }
    let mine: Vec<Arc<Link>> = links()
        .lock()
        .unwrap()
        .values()
        .filter(|link| link.home.as_ref().is_some_and(|home| Arc::ptr_eq(home, &listener.home)))
        .cloned()
        .collect();
    for link in mine {
        end(&link);
    }
}

fn listener() -> &'static Mutex<Option<Arc<Listener>>> {
    static ONE: OnceLock<Mutex<Option<Arc<Listener>>>> = OnceLock::new();
    ONE.get_or_init(|| Mutex::new(None))
}

// ------------------------------------------------------------ the core's methods

fn key_arg(a: &Value, name: &str) -> Result<Option<Vec<u8>>, String> {
    match a.get(name) {
        None | Some(Value::Null) => Ok(None),
        Some(value) => value
            .as_str()
            .and_then(unhex32)
            .map(Some)
            .ok_or_else(|| format!("argument '{name}' is not a key")),
    }
}

fn private_arg(a: &Value) -> Result<Vec<u8>, String> {
    key_arg(a, "private")?.ok_or_else(|| "missing argument 'private'".to_string())
}

fn hello_arg(a: &Value) -> Result<Value, String> {
    a.get("hello").filter(|hello| hello.is_object()).cloned().ok_or_else(|| "missing argument 'hello'".to_string())
}

fn port_arg(a: &Value) -> Result<u16, String> {
    u16::try_from(arg_u64(a, "port", 0)).map_err(|_| "argument 'port' is not a port".to_string())
}

/// `{}` → `{private, public}`: a new key for this copy, as hex.
pub fn identity(_a: &Value) -> CallResult {
    let words = |e: snow::Error| format!("a key could not be made: {e}");
    let pair = Builder::new(PATTERN.parse().map_err(words)?).generate_keypair().map_err(words)?;
    Ok(json!({"private": hex(&pair.private), "public": hex(&pair.public)}))
}

/// `{port, private, hello, prime?}` → `{port}`. Opens the worker's port on
/// every IPv4 address of this machine; port 0 picks a free one.
pub fn listen(a: &Value) -> CallResult {
    let (port, private, hello, prime) = (port_arg(a)?, private_arg(a)?, hello_arg(a)?, key_arg(a, "prime")?);
    let mut one = listener().lock().unwrap();
    if one.is_some() {
        return Err("this copy is accepting an alliance already".into());
    }
    let opened = open(port, private, hello, prime)?;
    let port = opened.port;
    *one = Some(opened);
    Ok(json!({ "port": port }))
}

/// `{}` closes the worker's port and the links that came in through it.
pub fn unlisten(_a: &Value) -> CallResult {
    let one = listener().lock().unwrap().take();
    if let Some(one) = one {
        shut(&one);
    }
    Ok(json!(true))
}

/// `{host, port, private, hello, worker?}` → `{link}`. Calls a worker. With
/// `worker`, its key, the two are allied at once if the worker agrees it knows
/// this prime; without, a request to form an alliance is made.
pub fn connect(a: &Value) -> CallResult {
    let (host, port, private, hello) = (arg_str(a, "host")?, port_arg(a)?, private_arg(a)?, hello_arg(a)?);
    let worker = key_arg(a, "worker")?;
    let stream = reach(host, port)?;
    let _ = stream.set_nodelay(true);
    let (link, inbox) = new_link(&stream, None).map_err(|e| e.to_string())?;
    let id = link.id;
    thread::spawn(move || {
        let over = ask(&link, stream, &inbox, &private, &hello, worker.is_some());
        finish(&link, over);
    });
    Ok(json!({ "link": id }))
}

/// `{link, allow}`: the owner's answer, on the worker, to the request whose
/// code is on show.
pub fn allow(a: &Value) -> CallResult {
    let id = arg_u64(a, "link", 0);
    let link = links().lock().unwrap().get(&id).cloned();
    let link = link.filter(|link| link.asking.load(Ordering::SeqCst)).ok_or("that request has gone")?;
    let sent = link.signals.lock().unwrap().send(Signal::Allow(arg_bool(a, "allow", false)));
    sent.map_err(|_| "that request has gone".to_string())?;
    Ok(json!(true))
}

/// `{link}` ends a link, whatever state it is in.
pub fn close(a: &Value) -> CallResult {
    let id = arg_u64(a, "link", 0);
    let link = links().lock().unwrap().get(&id).cloned();
    if let Some(link) = link {
        end(&link);
    }
    Ok(json!(true))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc::Receiver;
    use std::time::Instant;

    /// Every test shares the core's one event sink, so each keeps what it has
    /// seen and looks through it for the events of its own links.
    struct Events {
        rx: Receiver<Value>,
        seen: Vec<Value>,
    }

    fn listen_for_events() -> Events {
        Events { rx: crate::rpc::tests::listen(), seen: Vec::new() }
    }

    impl Events {
        fn wait(&mut self, what: &str, wanted: impl Fn(&Value) -> bool) -> Value {
            if let Some(at) = self.seen.iter().position(&wanted) {
                return self.seen.remove(at);
            }
            let until = Instant::now() + Duration::from_secs(10);
            loop {
                let left = until.saturating_duration_since(Instant::now());
                let event = self.rx.recv_timeout(left).unwrap_or_else(|_| panic!("no {what}"));
                if wanted(&event) {
                    return event;
                }
                self.seen.push(event);
            }
        }

        fn none(&mut self, what: &str, within: Duration, unwanted: impl Fn(&Value) -> bool) {
            let until = Instant::now() + within;
            loop {
                assert!(!self.seen.iter().any(&unwanted), "there was {what}");
                let left = until.saturating_duration_since(Instant::now());
                match self.rx.recv_timeout(left) {
                    Ok(event) => self.seen.push(event),
                    Err(_) => return,
                }
            }
        }
    }

    fn of_link(link: u64, name: &'static str) -> impl Fn(&Value) -> bool {
        move |e| e["kind"] == "alliance" && e["link"] == link && e["event"] == name
    }

    /// A worker does not choose its link's number, so its events are found by
    /// the key of the prime that called.
    fn from_key<'a>(key: &'a str, name: &'static str) -> impl Fn(&Value) -> bool + 'a {
        move |e| e["kind"] == "alliance" && e["event"] == name && e["key"] == key
    }

    fn of_session(id: u64, kind: &'static str) -> impl Fn(&Value) -> bool {
        move |e| e["session"] == id && e["kind"] == kind
    }

    struct Side {
        private: String,
        public: String,
    }

    fn side() -> Side {
        let made = identity(&json!({})).unwrap();
        Side { private: made["private"].as_str().unwrap().into(), public: made["public"].as_str().unwrap().into() }
    }

    fn worker(me: &Side, prime: Option<&str>) -> Arc<Listener> {
        open(0, unhex(&me.private).unwrap(), json!({"name": "the worker"}), prime.map(|p| unhex(p).unwrap())).unwrap()
    }

    fn call(me: &Side, port: u16, worker: Option<&str>) -> u64 {
        let mut a = json!({"host": "127.0.0.1", "port": port, "private": me.private, "hello": {"name": "the prime"}});
        if let Some(worker) = worker {
            a["worker"] = json!(worker);
        }
        connect(&a).unwrap()["link"].as_u64().unwrap()
    }

    /// Calls and waits for both codes. Returns the prime's link and the worker's.
    fn request(events: &mut Events, p: &Side, port: u16) -> (u64, u64, Value, Value) {
        let at_prime = call(p, port, None);
        let shown = events.wait("code on the prime", of_link(at_prime, "code"));
        let asked = events.wait("code on the worker", from_key(&p.public, "code"));
        (at_prime, asked["link"].as_u64().unwrap(), shown, asked)
    }

    fn form(events: &mut Events, p: &Side, port: u16) -> (u64, u64) {
        let (at_prime, at_worker, _, _) = request(events, p, port);
        allow(&json!({"link": at_worker, "allow": true})).unwrap();
        events.wait("allied on the prime", of_link(at_prime, "allied"));
        events.wait("allied on the worker", of_link(at_worker, "allied"));
        (at_prime, at_worker)
    }

    #[test]
    fn an_alliance_forms_when_the_worker_allows() {
        let mut events = listen_for_events();
        let (p, w) = (side(), side());
        let listener = worker(&w, None);
        let (at_prime, at_worker, shown, asked) = request(&mut events, &p, listener.port);

        let code = shown["code"].as_str().unwrap();
        assert_eq!(code.len(), 6);
        assert!(code.bytes().all(|b| b.is_ascii_digit()), "{code}");
        assert_eq!(asked["code"], shown["code"]);
        assert_eq!(shown["key"], w.public.as_str());
        assert_eq!(asked["key"], p.public.as_str());
        assert_eq!(shown["hello"], json!({"name": "the worker"}));
        assert_eq!(asked["hello"], json!({"name": "the prime"}));

        allow(&json!({"link": at_worker, "allow": true})).unwrap();
        let on_prime = events.wait("allied on the prime", of_link(at_prime, "allied"));
        let on_worker = events.wait("allied on the worker", of_link(at_worker, "allied"));
        assert_eq!(on_prime["hello"], json!({"name": "the worker"}));
        assert_eq!(on_prime["key"], w.public.as_str());
        assert_eq!(on_worker["hello"], json!({"name": "the prime"}));
        assert_eq!(on_worker["key"], p.public.as_str());

        let question = json!({"jsonrpc": "2.0", "id": 1, "method": "ping", "params": {"text": "héllo"}});
        crate::rpc::send(&json!({"session": at_prime, "message": question})).unwrap();
        assert_eq!(events.wait("the question", of_session(at_worker, "message"))["message"], question);
        let answer = json!({"jsonrpc": "2.0", "id": 1, "result": [1, "two"]});
        crate::rpc::send(&json!({"session": at_worker, "message": answer})).unwrap();
        assert_eq!(events.wait("the answer", of_session(at_prime, "message"))["message"], answer);
        shut(&listener);
    }

    #[test]
    fn a_refusal_ends_the_request() {
        let mut events = listen_for_events();
        let (p, w) = (side(), side());
        let listener = worker(&w, None);
        let (at_prime, at_worker, _, _) = request(&mut events, &p, listener.port);
        allow(&json!({"link": at_worker, "allow": false})).unwrap();
        assert_eq!(events.wait("the refusal", of_link(at_prime, "refused"))["reason"], "refused");
        // The worker is free to be asked again.
        let (again, _, _, _) = request(&mut events, &p, listener.port);
        assert_ne!(again, at_prime);
        shut(&listener);
    }

    #[test]
    fn closing_a_link_tells_the_other_side() {
        let mut events = listen_for_events();
        let (p, w) = (side(), side());
        let listener = worker(&w, None);
        let (at_prime, at_worker) = form(&mut events, &p, listener.port);
        close(&json!({"link": at_prime})).unwrap();
        events.wait("the end on the prime", of_session(at_prime, "exit"));
        events.wait("the end on the worker", of_session(at_worker, "exit"));
        assert!(crate::rpc::send(&json!({"session": at_prime, "message": {}})).is_err());
        shut(&listener);
    }

    #[test]
    fn a_message_too_large_is_refused_and_the_link_stays_up() {
        let mut events = listen_for_events();
        let (p, w) = (side(), side());
        let listener = worker(&w, None);
        let (at_prime, at_worker) = form(&mut events, &p, listener.port);
        let large = "x".repeat(70_000);
        assert!(crate::rpc::send(&json!({"session": at_prime, "message": large})).is_err());
        crate::rpc::send(&json!({"session": at_prime, "message": {"small": true}})).unwrap();
        assert_eq!(events.wait("the small message", of_session(at_worker, "message"))["message"], json!({"small": true}));
        shut(&listener);
    }

    #[test]
    fn the_code_is_six_digits_of_the_three_inputs() {
        let one = code(&[0u8; 32], &[1u8; 32], &[2u8; 32]);
        assert_eq!(one, code(&[0u8; 32], &[1u8; 32], &[2u8; 32]));
        assert_eq!(one.len(), 6);
        assert!(one.bytes().all(|b| b.is_ascii_digit()));
        assert_ne!(one, code(&[0u8; 32], &[1u8; 32], &[3u8; 32]));
    }

    #[test]
    fn a_reveal_that_does_not_match_its_commitment_is_refused() {
        assert!(!commitment_holds(&sha256(b"a"), b"b"));
        assert!(commitment_holds(&sha256(b"a"), b"a"));
    }
}
