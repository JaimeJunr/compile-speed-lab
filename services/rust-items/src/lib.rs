mod pricing;
mod store;

use axum::{
    Json, Router,
    extract::{Path, State, rejection::JsonRejection},
    http::StatusCode,
    response::{IntoResponse, Response},
    routing::get,
};
use serde::{Deserialize, Serialize};
use sqlx::PgPool;

use pricing::{PricingError, quote};
use store::{Item, create_item, delete_item, get_item, list_items};

pub use store::{OpenError, open};

pub fn router(pool: PgPool) -> Router {
    Router::new()
        .route("/health", get(health))
        .route("/items", get(list).post(create))
        .route("/items/{id}", get(fetch).delete(delete))
        .with_state(pool)
}

#[derive(Debug, thiserror::Error)]
enum ApiError {
    #[error("invalid_json")]
    Json,
    #[error("invalid_id")]
    Id,
    #[error("not_found")]
    NotFound,
    #[error(transparent)]
    Pricing(#[from] PricingError),
    #[error("database_error")]
    Database(#[from] sqlx::Error),
    #[error("database_unavailable")]
    Unavailable(sqlx::Error),
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        #[derive(Serialize)]
        struct ErrorBody {
            error: String,
        }

        let status = match &self {
            Self::Json | Self::Id | Self::Pricing(_) => StatusCode::BAD_REQUEST,
            Self::NotFound => StatusCode::NOT_FOUND,
            Self::Database(err) => {
                eprintln!("database: {err}");
                StatusCode::INTERNAL_SERVER_ERROR
            }
            Self::Unavailable(err) => {
                eprintln!("health: {err}");
                StatusCode::SERVICE_UNAVAILABLE
            }
        };
        (
            status,
            Json(ErrorBody {
                error: self.to_string(),
            }),
        )
            .into_response()
    }
}

#[derive(Serialize)]
struct Health {
    status: &'static str,
}

async fn health(State(pool): State<PgPool>) -> Result<Json<Health>, ApiError> {
    let mut connection = pool.acquire().await.map_err(ApiError::Unavailable)?;
    sqlx::Connection::ping(&mut *connection)
        .await
        .map_err(ApiError::Unavailable)?;
    Ok(Json(Health { status: "ok" }))
}

#[derive(Deserialize)]
struct CreateItemRequest {
    name: String,
    price_cents: i32,
    quantity: Option<i32>,
}

async fn create(
    State(pool): State<PgPool>,
    payload: Result<Json<CreateItemRequest>, JsonRejection>,
) -> Result<(StatusCode, Json<Item>), ApiError> {
    let Json(input) = payload.map_err(|_| ApiError::Json)?;
    let (name, price) = quote(&input.name, input.price_cents, input.quantity.unwrap_or(1))?;
    let item = create_item(&pool, name, price).await?;
    Ok((StatusCode::CREATED, Json(item)))
}

async fn list(State(pool): State<PgPool>) -> Result<Json<Vec<Item>>, ApiError> {
    Ok(Json(list_items(&pool).await?))
}

async fn fetch(State(pool): State<PgPool>, Path(id): Path<String>) -> Result<Json<Item>, ApiError> {
    let item = get_item(&pool, item_id(&id)?)
        .await?
        .ok_or(ApiError::NotFound)?;
    Ok(Json(item))
}

async fn delete(
    State(pool): State<PgPool>,
    Path(id): Path<String>,
) -> Result<StatusCode, ApiError> {
    if delete_item(&pool, item_id(&id)?).await? == 0 {
        return Err(ApiError::NotFound);
    }
    Ok(StatusCode::NO_CONTENT)
}

fn item_id(value: &str) -> Result<i64, ApiError> {
    let id = value.parse::<i64>().map_err(|_| ApiError::Id)?;
    if id <= 0 {
        return Err(ApiError::Id);
    }
    Ok(id)
}
