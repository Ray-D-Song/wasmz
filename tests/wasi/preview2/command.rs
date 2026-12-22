fn main() {
    let args: Vec<_> = std::env::args().skip(1).collect();
    println!("hello: {}", args.join(","));
    if args.iter().any(|a| a == "exit") {
        std::process::exit(7);
    }
}
