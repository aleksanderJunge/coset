use anyhow::{bail, ensure, Context, Result};
use clap::{Parser, Subcommand};
use coset::agent::{Paths, LINE_LIMIT};
use coset::relay::{Policy, Relay};
use coset::wire::Invite;
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{Shutdown, SocketAddr};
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
    /// Reconnect to configured peers.
    Resume { folder: PathBuf },
    /// Keep a shared folder running after the editor exits, or turn this off.
    Background {
        folder: PathBuf,
        #[arg(value_parser=["on","off"])]
        mode: String,
    },
    /// Stop the local process for this project.
    Stop { folder: PathBuf },
    /// Start a room. Invite on stdout grants edit access to the project and its history.
    Share {
        folder: PathBuf,
        #[arg(long)]
        relay: Option<String>,
        #[arg(long)]
        nearby: bool,
        #[arg(long, default_value_t = 0)]
        port: u16,
        #[arg(long)]
        background: bool,
    },
    /// Read one invite from stdin and connect an empty folder.
    Join {
        folder: PathBuf,
        #[arg(long)]
        background: bool,
    },
    /// Display an existing invite.
    Invite { folder: PathBuf },
    /// Forget a connection. Local files, history and other replicas are retained.
    Disconnect { folder: PathBuf },
    /// Check an invite without connecting. Reads it from stdin.
    Inspect,
    /// Run a persistent, content-encrypted WebSocket relay.
    Relay {
        #[arg(long, default_value = "127.0.0.1:7654")]
        bind: SocketAddr,
        #[arg(long, default_value = "coset-relay.sqlite")]
        store: PathBuf,
        /// Limit the SQLite database size. Leave extra room for its write-ahead log.
        #[arg(long)]
        max_store_mib: Option<u32>,
        /// Read the room creation credential from a service-owned file.
        #[arg(long)]
        create_token_file: Option<PathBuf>,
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
        .env_remove("COSET_CREATE_TOKEN")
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
            if let Some(code) = v["result"]["code"].as_str() {
                println!("{code}")
            } else {
                println!("{}", serde_json::to_string_pretty(&v["result"])?)
            }
            return Ok(());
        }
    }
    bail!("Service disconnected")
}
fn read_code() -> Result<String> {
    let mut s = String::new();
    std::io::stdin().lock().take(4096).read_line(&mut s)?;
    Ok(s.trim().to_owned())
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
        Action::Agent{folder,automatic}=>runtime()?.block_on(coset::agent::run(Paths::new(&folder)?,!automatic)),
        Action::Connect{folder}=>stream(&folder),
        Action::Status{folder}=>one(&folder,json!({"op":"status"})),
        Action::Stop{folder}=>one(&folder,json!({"op":"stop"})),
        Action::Flush{folder}=>one(&folder,json!({"op":"flush"})),
        Action::Background{folder,mode}=>one(&folder,json!({"op":"background","enabled":mode=="on"})),
        Action::Pause{folder}=>one(&folder,json!({"op":"pause"})),
        Action::Resume{folder}=>one(&folder,json!({"op":"resume"})),
        Action::Invite{folder}=>one(&folder,json!({"op":"invite"})),
        Action::Disconnect{folder}=>one(&folder,json!({"op":"disconnect"})),
        Action::Inspect=>{
            let i=Invite::parse(&read_code()?)?;
            println!("{}",json!({"url":i.url,"nearby":i.nearby}));
            Ok(())
        }
        Action::Share{folder,relay,nearby,port,background}=>{
            let mode=match (relay.is_some(),nearby){(true,true)=>"hybrid",(true,false)=>"relay",(false,true)=>"nearby",_=>"device"};
            one(&folder,json!({"op":"share","mode":mode,"url":relay,"port":port,"background":background,"createToken":std::env::var("COSET_CREATE_TOKEN").ok()}))
        }
        Action::Join{folder,background}=>{
            ensure!(std::fs::read_dir(&folder)?.all(|e|e.is_ok_and(|e|e.file_name()==".DS_Store")),"Join in an empty folder");
            one(&folder,json!({"op":"join","code":read_code()?,"background":background}))
        }
        Action::Relay{bind,store,max_store_mib,create_token_file}=>runtime()?.block_on(async move{
            let create_token=if let Some(file)=create_token_file{
                let secret=std::fs::read_to_string(file).context("Reading creation credential")?;
                let token=secret.trim().to_owned();
                ensure!((24..=512).contains(&token.len()),"Expected a creation credential of 24 to 512 characters");
                Some(token)
            }else{std::env::var("COSET_CREATE_TOKEN").ok().filter(|s|!s.is_empty())};
            ensure!(bind.ip().is_loopback()||create_token.as_ref().is_some_and(|s|s.len()>=24),"Set COSET_CREATE_TOKEN (at least 24 characters) before binding a relay outside localhost");
            let relay=Relay::open(&store,Policy{only_room:None,create_token}).context("Opening relay store")?;
            if let Some(size)=max_store_mib{relay.limit_mib(size)?;}
            let listener=tokio::net::TcpListener::bind(bind).await?;
            println!("Coset relay listening at ws://{}",listener.local_addr()?);
            std::io::stdout().flush()?;
            relay.run(listener).await
        })
    }
}
