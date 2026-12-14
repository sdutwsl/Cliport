fn main() -> std::io::Result<()> {
    println!("cargo:rerun-if-changed=cliport.proto");
    prost_build::compile_protos(&["cliport.proto"], &["."])
}
