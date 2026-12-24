use chrono::{DateTime, Utc};
use serde::Serialize;
use sqlx::{FromRow, PgPool, migrate::MigrateError};

pub async fn open(database_url: &str) -> Result<PgPool, OpenError> {
    let pool = PgPool::connect(database_url).await?;
    sqlx::migrate!().run(&pool).await?;
    Ok(pool)
}

#[derive(Debug, thiserror::Error)]
pub enum OpenError {
    #[error("conexão com o Postgres: {0}")]
    Connect(#[from] sqlx::Error),
    #[error("migrações: {0}")]
    Migrate(#[from] MigrateError),
}

#[derive(FromRow, Serialize)]
pub(crate) struct Item {
    id: i64,
    name: String,
    price_cents: i32,
    created_at: DateTime<Utc>,
}

pub(crate) async fn create_item(pool: &PgPool, name: &str, price_cents: i32) -> sqlx::Result<Item> {
    sqlx::query_as(
        "INSERT INTO items (name, price_cents) VALUES ($1, $2)
         RETURNING id, name, price_cents, created_at",
    )
    .bind(name)
    .bind(price_cents)
    .fetch_one(pool)
    .await
}

pub(crate) async fn list_items(pool: &PgPool) -> sqlx::Result<Vec<Item>> {
    sqlx::query_as("SELECT id, name, price_cents, created_at FROM items ORDER BY id")
        .fetch_all(pool)
        .await
}

pub(crate) async fn get_item(pool: &PgPool, id: i64) -> sqlx::Result<Option<Item>> {
    sqlx::query_as("SELECT id, name, price_cents, created_at FROM items WHERE id = $1")
        .bind(id)
        .fetch_optional(pool)
        .await
}

pub(crate) async fn delete_item(pool: &PgPool, id: i64) -> sqlx::Result<u64> {
    let result = sqlx::query("DELETE FROM items WHERE id = $1")
        .bind(id)
        .execute(pool)
        .await?;
    Ok(result.rows_affected())
}
