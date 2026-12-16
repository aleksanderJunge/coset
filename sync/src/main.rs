#[cfg(any(target_os = "linux", feature = "loopback-tests"))]
use anyhow::Context;
use anyhow::{bail, ensure, Result};
use clap::{Parser, Subcommand};
use coset::agent::{Paths, LINE_LIMIT};
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Read, Write};
use std::net::Shutdown;
use std::os::unix::net::UnixStream;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Duration;

#[derive(Parser)]
#[command(
    version,
    about = "Local-first collaboration for ordinary project folders"
)]
struct Cli {
    #[command(subcommand)]
    command: Action,
}

#[derive(Subcommand)]
enum Action {
    /// Run a foreground folder service until interrupted.
    Agent {
        folder: PathBuf,
        #[arg(long, hide = true)]
        automatic: bool,
    },
    /// Stream JSON lines to an editor. Starts a user-owned service if needed.
    Connect { folder: PathBuf },
    /// Print project status as JSON.
    Status { folder: PathBuf },
    /// Flush outstanding filesystem operations.
    Flush { folder: PathBuf },
    /// Pause network connections. Changes continue locally.
    Pause { folder: PathBuf },
    /// Reconnect to Coset’s project service.
    Resume { folder: PathBuf },
    /// Keep a shared folder running after the editor exits, or turn this off.
    Background {
        folder: PathBuf,
        #[arg(value_parser=["on","off"])]
        mode: String,
    },
    /// Stop the local process for this project.
    Stop { folder: PathBuf },
    /// Stop syncing a folder while retaining its files and local history.
    Disconnect { folder: PathBuf },
    /// Start the authenticated service behind the TLS gateway.
    #[cfg(any(target_os = "linux", feature = "loopback-tests"))]
    Relay {
        #[arg(long, default_value_t = 7654)]
        port: u16,
        #[arg(long)]
        store: PathBuf,
        #[arg(long)]
        max_store_mib: Option<u32>,
    },
    /// Mint a single-use registration credential on the server.
    #[cfg(any(target_os = "linux", feature = "loopback-tests"))]
    IssueActivation {
        #[arg(long)]
        store: PathBuf,
    },
}
fn attach(paths: &Paths, start: bool) -> Result<UnixStream> {
    if let Ok(link) = UnixStream::connect(&paths.socket) {
        return Ok(link);
    }
    ensure!(start, "No active service");
    let log = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(paths.home.join("agent.log"))?;
    let mut child = Command::new(std::env::current_exe()?)
        .arg("agent")
        .arg("--automatic")
        .arg(&paths.root)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(log)
        .process_group(0)
        .spawn()?;
    for _ in 0..800 {
        if let Ok(link) = UnixStream::connect(&paths.socket) {
            return Ok(link);
        }
        if child.try_wait()?.is_some() {
            // Another editor may have won the launch race.
            std::thread::sleep(Duration::from_millis(120));
            if let Ok(link) = UnixStream::connect(&paths.socket) {
                return Ok(link);
            }
            let log = std::fs::read_to_string(paths.home.join("agent.log")).unwrap_or_default();
            bail!(
                "Cannot start service: {}",
                log.lines().rev().take(4).collect::<Vec<_>>().join(" ")
            );
        }
        std::thread::sleep(Duration::from_millis(25));
    }
    bail!("Service timed out")
}
fn stream(folder: &Path) -> Result<()> {
    let mut input = attach(&Paths::new(folder)?, true)?;
    let mut output = input.try_clone()?;
    std::thread::spawn(move || {
        let mut stdin = std::io::stdin().lock();
        let _ = std::io::copy(&mut stdin, &mut output);
        let _ = output.shutdown(Shutdown::Write);
    });
    let mut stdout = std::io::stdout().lock();
    let mut b = [0_u8; 32768];
    loop {
        let n = input.read(&mut b)?;
        if n == 0 {
            break;
        }
        stdout.write_all(&b[..n])?;
        stdout.flush()?;
    }
    Ok(())
}
fn one(folder: &Path, mut cmd: Value) -> Result<()> {
    let mut link = attach(&Paths::new(folder)?, cmd["op"] != "stop")?;
    link.set_read_timeout(Some(Duration::from_secs(30)))?;
    cmd["rid"] = json!(1);
    writeln!(&mut link, "{cmd}")?;
    for line in BufReader::new(link).lines() {
        let line = line?;
        ensure!(line.len() <= LINE_LIMIT, "Oversized response");
        let v: Value = serde_json::from_str(&line)?;
        if v["type"] == "reply" && v["rid"] == 1 {
            if v["ok"] != true {
                bail!("{}", v["error"].as_str().unwrap_or("Command failed"))
            }
            println!("{}", serde_json::to_string_pretty(&v["result"])?);
            return Ok(());
        }
    }
    bail!("Service disconnected")
}
fn runtime() -> Result<tokio::runtime::Runtime> {
    Ok(tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()?)
}
fn main() -> Result<()> {
    unsafe {
        libc::umask(0o077);
    }
    match Cli::parse().command {
        Action::Agent { folder, automatic } => {
            runtime()?.block_on(coset::agent::run(Paths::new(&folder)?, !automatic))
        }
        Action::Connect { folder } => stream(&folder),
        Action::Status { folder } => one(&folder, json!({"op":"status"})),
        Action::Stop { folder } => one(&folder, json!({"op":"stop"})),
        Action::Flush { folder } => one(&folder, json!({"op":"flush"})),
        Action::Background { folder, mode } => {
            one(&folder, json!({"op":"background","enabled":mode=="on"}))
        }
        Action::Pause { folder } => one(&folder, json!({"op":"pause"})),
        Action::Resume { folder } => one(&folder, json!({"op":"resume"})),
        Action::Disconnect { folder } => one(&folder, json!({"op":"disconnect"})),
        #[cfg(any(target_os = "linux", feature = "loopback-tests"))]
        Action::IssueActivation { store } => {
            println!("{}", coset::directory::issue_on_server(&store)?);
            Ok(())
        }
        #[cfg(any(target_os = "linux", feature = "loopback-tests"))]
        Action::Relay {
            port,
            store,
            max_store_mib,
        } => runtime()?.block_on(async move {
            let relay = coset::relay::Relay::open(&store).context("Opening project store")?;
            if let Some(size) = max_store_mib {
                relay.limit_mib(size)?;
            }
            let listener =
                tokio::net::TcpListener::bind((std::net::Ipv4Addr::LOCALHOST, port)).await?;
            println!("Coset listening at ws://{}/sync", listener.local_addr()?);
            std::io::stdout().flush()?;
            relay.run(listener).await
        }),
    }
}
