fn main() {
    // A macro incorpora os SQLs no binário, inclusive migrações adicionadas depois do primeiro build.
    println!("cargo:rerun-if-changed=migrations");
}
