use std::fs::{self, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    match std::env::args().nth(1).as_deref() {
        Some("operations") => operations(),
        Some("write") => {
            fs::create_dir("/sandbox/sub")?;
            let mut file = OpenOptions::new()
                .read(true)
                .write(true)
                .create_new(true)
                .open("/sandbox/sub/data")?;
            file.write_all(b"hello")?;
            file.seek(SeekFrom::Start(1))?;
            file.write_all(b"A")?;
            file.sync_all()?;
            OpenOptions::new()
                .append(true)
                .open("/sandbox/sub/data")?
                .write_all(b"!")?;
            fs::hard_link("/sandbox/sub/data", "/sandbox/sub/hard")?;
            let (sandbox, _) = wasip2::filesystem::preopens::get_directories()
                .into_iter()
                .find(|(_, path)| path == "/sandbox")
                .unwrap();
            sandbox.symlink_at("sub/data", "link").unwrap();
            assert_eq!(fs::read_to_string("/sandbox/link")?, "hAllo!");
            assert_eq!(fs::read_link("/sandbox/link")?.to_str(), Some("sub/data"));
            let entries = fs::read_dir("/sandbox/sub")?.collect::<Result<Vec<_>, _>>()?;
            assert_eq!(entries.len(), 2);
            fs::rename("/sandbox/sub/hard", "/sandbox/moved")?;
            fs::remove_file("/sandbox/link")?;
            fs::remove_file("/sandbox/sub/data")?;
            fs::remove_dir("/sandbox/sub")?;
            println!("{}", fs::read_to_string("/sandbox/moved")?);
        }
        Some("read") => {
            println!("{}", fs::read_to_string("/sandbox/data")?);
            assert!(fs::write("/sandbox/denied", b"no").is_err());
        }
        Some("denied") => {
            assert!(fs::read("/sandbox/data").is_err());
            assert!(fs::write("/sandbox/denied", b"no").is_err());
            println!("denied");
        }
        Some("escape") => {
            assert!(fs::read("/sandbox/escape").is_err());
            assert!(fs::write("/sandbox/escape", b"no").is_err());
            assert!(fs::read("/sandbox/../outside").is_err());
            println!("contained");
        }
        Some("stdio") => {
            let mut input = String::new();
            std::io::stdin().read_to_string(&mut input)?;
            print!("{input}");
            eprintln!("eof");
        }
        Some("env") => {
            assert!(std::env::var("WASMZ_HOST_SECRET").is_err());
            println!("{}", std::env::var("VISIBLE")?);
            println!("{}", wasip2::cli::environment::initial_cwd().unwrap());
        }
        Some("two") => {
            println!(
                "{}:{}",
                fs::read_to_string("/one/data")?,
                fs::read_to_string("/two/data")?
            );
        }
        _ => return Err("expected test mode".into()),
    }
    Ok(())
}

// Exercise the provider through real canonical lowering, including an I/O
// error that can be inspected by both filesystem and HTTP bindings.
fn operations() {
    use wasip2::{
        cli::{terminal_stderr, terminal_stdin, terminal_stdout},
        clocks::{monotonic_clock as mono, wall_clock as wall},
        filesystem::{preopens, types::*},
        io::{poll::poll, streams::StreamError},
        random::{insecure, insecure_seed, random},
    };
    let _ = terminal_stdin::get_terminal_stdin();
    let _ = terminal_stdout::get_terminal_stdout();
    let _ = terminal_stderr::get_terminal_stderr();
    assert!(wall::now().nanoseconds < 1_000_000_000);
    let _ = wall::resolution();
    assert!(mono::resolution() > 0);
    let then = mono::now();
    let a = mono::subscribe_instant(then);
    let b = mono::subscribe_duration(0);
    assert!(!poll(&[&a, &b]).is_empty());
    assert_eq!(
        insecure_seed::insecure_seed(),
        insecure_seed::insecure_seed()
    );
    assert_eq!(random::get_random_bytes(11).len(), 11);
    assert_eq!(insecure::get_insecure_random_bytes(13).len(), 13);
    let _ = random::get_random_u64();
    let _ = insecure::get_insecure_random_u64();
    let (dir, _) = preopens::get_directories().pop().unwrap();
    let flags = DescriptorFlags::READ | DescriptorFlags::WRITE;
    let path = PathFlags::empty();
    let file = dir
        .open_at(path, "operations", OpenFlags::CREATE, flags)
        .unwrap();
    assert!(file.get_flags().unwrap().contains(flags));
    assert_eq!(file.get_type().unwrap(), DescriptorType::RegularFile);
    assert!(file.is_same_object(&file));
    file.set_size(8).unwrap();
    file.advise(0, 8, Advice::Normal).unwrap();
    assert_eq!(file.write(b"abcdefgh", 0).unwrap(), 8);
    assert_eq!(file.read(3, 1).unwrap().0, b"bcd");
    file.sync_data().unwrap();
    file.set_times(NewTimestamp::NoChange, NewTimestamp::Now)
        .unwrap();
    dir.set_times_at(
        path,
        "operations",
        NewTimestamp::Now,
        NewTimestamp::NoChange,
    )
    .unwrap();
    assert_eq!(dir.stat_at(path, "operations").unwrap().size, 8);
    let input = file.read_via_stream(0).unwrap();
    let output = file.write_via_stream(8).unwrap();
    assert!(!poll(&[&input.subscribe(), &output.subscribe()]).is_empty());
    assert_eq!(input.skip(1).unwrap(), 1);
    assert_eq!(input.blocking_skip(1).unwrap(), 1);
    assert_eq!(output.splice(&input, 2).unwrap(), 2);
    assert_eq!(output.blocking_splice(&input, 2).unwrap(), 2);
    assert!(output.check_write().unwrap() >= 2);
    output.write_zeroes(2).unwrap();
    output.flush().unwrap();
    output.blocking_write_zeroes_and_flush(2).unwrap();
    assert_eq!(file.read(8, 8).unwrap().0, b"cdef\0\0\0\0");
    match file.read_via_stream(u64::MAX).unwrap().blocking_read(1) {
        Err(StreamError::LastOperationFailed(e)) => {
            assert!(!e.to_debug_string().is_empty());
            assert!(filesystem_error_code(&e).is_some());
            assert!(wasip2::http::types::http_error_code(&e).is_none());
        }
        _ => panic!("expected an out-of-range file offset to fail"),
    }
    println!("operations passed");
}
