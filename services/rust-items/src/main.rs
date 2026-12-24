use std::{env, error::Error, io};
use tokio::net::TcpListener;

#[tokio::main]
async fn main() -> Result<(), Box<dyn Error>> {
    let database_url = env::var("DATABASE_URL")
        .ok()
        .filter(|url| !url.is_empty())
        .ok_or_else(|| io::Error::other("defina DATABASE_URL"))?;
    let addr = env::var("LISTEN_ADDR")
        .ok()
        .filter(|addr| !addr.is_empty())
        .unwrap_or_else(|| "127.0.0.1:8080".into());
    let pool = rust_items::open(&database_url).await?;

    let listener = TcpListener::bind(addr).await?;
    println!("{}", listener.local_addr()?);
    axum::serve(listener, rust_items::router(pool)).await?;
    Ok(())
}
