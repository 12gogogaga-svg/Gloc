//! gloc_core: tiny C API around idevice for on-device location simulation.
//!
//! Flow: pairing file + loopback tunnel (LocalDevVPN, 10.7.0.1) -> lockdown ->
//! CoreDeviceProxy -> software tunnel -> RSD -> DVT remote server -> LocationSimulation.
//! One worker thread owns the connection, because the simulation only lasts while the
//! connection is kept open.

use std::ffi::{c_char, CStr, CString};
use std::net::IpAddr;
use std::sync::mpsc as std_mpsc;
use std::sync::Mutex;

use idevice::{
    core_device_proxy::CoreDeviceProxy,
    dvt::{location_simulation::LocationSimulationClient, remote_server::RemoteServerClient},
    pairing_file::PairingFile,
    provider::TcpProvider,
    rsd::RsdHandshake,
    IdeviceService, ReadWrite,
};
use tokio::sync::{mpsc, oneshot};

enum Cmd {
    Set(f64, f64, oneshot::Sender<Result<(), String>>),
    Clear(oneshot::Sender<Result<(), String>>),
    Stop,
}

struct Session {
    tx: mpsc::UnboundedSender<Cmd>,
    thread: Option<std::thread::JoinHandle<()>>,
}

static SESSION: Mutex<Option<Session>> = Mutex::new(None);
static LAST_ERROR: Mutex<Option<CString>> = Mutex::new(None);

fn set_error(msg: impl Into<String>) {
    let s = msg.into().replace('\0', " ");
    *LAST_ERROR.lock().unwrap() = CString::new(s).ok();
}

async fn connect_and_serve(
    pairing: PairingFile,
    ip: IpAddr,
    mut rx: mpsc::UnboundedReceiver<Cmd>,
    ready: std_mpsc::Sender<Result<(), String>>,
) {
    let provider = TcpProvider {
        addr: ip,
        scope_id: None,
        pairing_file: pairing,
        label: "gloc".to_string(),
    };

    let setup = async {
        let proxy = CoreDeviceProxy::connect(&provider)
            .await
            .map_err(|e| format!("CoreDeviceProxy: {e:?}"))?;
        let rsd_port = proxy.tunnel_info().server_rsd_port;
        let adapter = proxy
            .create_software_tunnel()
            .map_err(|e| format!("tunnel: {e:?}"))?;
        let mut handle = adapter.to_async_handle();
        let rsd_stream = handle
            .connect(rsd_port)
            .await
            .map_err(|e| format!("RSD connect: {e:?}"))?;
        let mut hs = RsdHandshake::new(rsd_stream)
            .await
            .map_err(|e| format!("RSD handshake: {e:?}"))?;
        let rs: RemoteServerClient<Box<dyn ReadWrite>> = hs
            .connect(&mut handle)
            .await
            .map_err(|e| format!("DVT service: {e:?}"))?;
        Ok::<_, String>((handle, rs))
    };

    let (_handle, mut rs) = match setup.await {
        Ok(v) => {
            let _ = ready.send(Ok(()));
            v
        }
        Err(e) => {
            let _ = ready.send(Err(e));
            return;
        }
    };

    let mut sim = match LocationSimulationClient::new(&mut rs).await {
        Ok(s) => s,
        Err(e) => {
            // Nothing else can happen without the channel; report on every command.
            let msg = format!("LocationSimulation channel: {e:?}");
            while let Some(cmd) = rx.recv().await {
                match cmd {
                    Cmd::Set(_, _, r) | Cmd::Clear(r) => {
                        let _ = r.send(Err(msg.clone()));
                    }
                    Cmd::Stop => break,
                }
            }
            return;
        }
    };

    while let Some(cmd) = rx.recv().await {
        match cmd {
            Cmd::Set(lat, lon, r) => {
                let _ = r.send(sim.set(lat, lon).await.map_err(|e| format!("set: {e:?}")));
            }
            Cmd::Clear(r) => {
                let _ = r.send(sim.clear().await.map_err(|e| format!("clear: {e:?}")));
            }
            Cmd::Stop => break,
        }
    }
}

fn send(make: impl FnOnce(oneshot::Sender<Result<(), String>>) -> Cmd) -> i32 {
    let guard = SESSION.lock().unwrap();
    let Some(s) = guard.as_ref() else {
        set_error("not connected");
        return -1;
    };
    let (otx, orx) = oneshot::channel();
    if s.tx.send(make(otx)).is_err() {
        set_error("worker has stopped");
        return -2;
    }
    match orx.blocking_recv() {
        Ok(Ok(())) => 0,
        Ok(Err(e)) => {
            set_error(e);
            -3
        }
        Err(_) => {
            set_error("worker dropped the request");
            -2
        }
    }
}

/// Connect through the loopback tunnel. `pairing` is the pairing file content,
/// `ip` is the tunnel address as a C string (LocalDevVPN uses "10.7.0.1").
/// Returns 0 on success, negative on error (see `gloc_last_error`).
#[no_mangle]
pub unsafe extern "C" fn gloc_connect(pairing: *const u8, pairing_len: usize, ip: *const c_char) -> i32 {
    if pairing.is_null() || ip.is_null() {
        set_error("null argument");
        return -10;
    }
    gloc_disconnect();

    let bytes = std::slice::from_raw_parts(pairing, pairing_len);
    let pairing = match PairingFile::from_bytes(bytes) {
        Ok(p) => p,
        Err(e) => {
            set_error(format!("pairing file: {e:?}"));
            return -11;
        }
    };
    let ip: IpAddr = match CStr::from_ptr(ip).to_str().ok().and_then(|s| s.parse().ok()) {
        Some(ip) => ip,
        None => {
            set_error("bad ip address");
            return -12;
        }
    };

    let (tx, rx) = mpsc::unbounded_channel();
    let (ready_tx, ready_rx) = std_mpsc::channel();
    let thread = std::thread::spawn(move || {
        let rt = match tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
        {
            Ok(rt) => rt,
            Err(e) => {
                let _ = ready_tx.send(Err(format!("runtime: {e}")));
                return;
            }
        };
        rt.block_on(connect_and_serve(pairing, ip, rx, ready_tx));
    });

    match ready_rx.recv() {
        Ok(Ok(())) => {
            *SESSION.lock().unwrap() = Some(Session { tx, thread: Some(thread) });
            0
        }
        Ok(Err(e)) => {
            set_error(e);
            let _ = thread.join();
            -13
        }
        Err(_) => {
            set_error("worker exited during setup");
            -13
        }
    }
}

/// Simulate a location. Keeps the connection open so it stays simulated.
#[no_mangle]
pub extern "C" fn gloc_set(lat: f64, lon: f64) -> i32 {
    send(|r| Cmd::Set(lat, lon, r))
}

/// Return to the real location.
#[no_mangle]
pub extern "C" fn gloc_clear() -> i32 {
    send(Cmd::Clear)
}

/// Close the connection (also ends the simulation).
#[no_mangle]
pub extern "C" fn gloc_disconnect() {
    let session = SESSION.lock().unwrap().take();
    if let Some(mut s) = session {
        let _ = s.tx.send(Cmd::Stop);
        if let Some(t) = s.thread.take() {
            let _ = t.join();
        }
    }
}

/// 1 if connected.
#[no_mangle]
pub extern "C" fn gloc_is_connected() -> i32 {
    SESSION.lock().unwrap().is_some() as i32
}

/// Last error message (valid until the next call that fails). Never null.
#[no_mangle]
pub extern "C" fn gloc_last_error() -> *const c_char {
    static EMPTY: &[u8] = b"\0";
    match LAST_ERROR.lock().unwrap().as_ref() {
        Some(c) => c.as_ptr(),
        None => EMPTY.as_ptr() as *const c_char,
    }
}
