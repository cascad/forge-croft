fn main() {
    let name = std::env::args()
        .nth(1)
        .unwrap_or_else(|| "Forge Croft".to_owned());
    println!("Hello, {name}!");
}
