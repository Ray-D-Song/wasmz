use std::fs::{self, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    match std::env::args().nth(1).as_deref() {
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
