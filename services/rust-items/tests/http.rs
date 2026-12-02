use std::env;

use axum::{
    Router,
    body::{Body, Bytes},
    http::{Method, Request, header::CONTENT_TYPE},
};
use chrono::{DateTime, Utc};
use http_body_util::BodyExt;
use serde_json::{Value, json};
use tower::ServiceExt;

#[tokio::test]
async fn http() {
    let Some(database_url) = env::var("DATABASE_URL").ok().filter(|url| !url.is_empty()) else {
        eprintln!("integração com Postgres pulada: DATABASE_URL ausente");
        return;
    };
    let pool = rust_items::open(&database_url)
        .await
        .expect("abrir Postgres");
    let mut client = TestClient {
        router: rust_items::router(pool),
        requests: 0,
    };
    assert_eq!(
        client.json(Method::GET, "/health", None, 200).await,
        json!({"status":"ok"})
    );
    for (payload, code) in [
        ("{", "invalid_json"),
        (r#"{"name":"Caneta"}"#, "invalid_json"),
        (r#"{"name":"  ","price_cents":101}"#, "invalid_name"),
        (r#"{"name":"Caneta","price_cents":0}"#, "invalid_price"),
        (
            r#"{"name":"Caneta","price_cents":101,"quantity":0}"#,
            "invalid_quantity",
        ),
    ] {
        assert_eq!(
            client
                .json(Method::POST, "/items", Some(payload), 400)
                .await,
            json!({"error":code})
        );
    }
    assert_eq!(
        client.json(Method::GET, "/items/abc", None, 400).await,
        json!({"error":"invalid_id"})
    );

    let created = client
        .json(
            Method::POST,
            "/items",
            Some(r#"{"name":" Caneta ","price_cents":101,"quantity":5}"#),
            201,
        )
        .await;
    let id = created["id"].as_i64().expect("id inteiro");
    assert!(id > 0);
    assert_eq!(created["name"], "Caneta");
    assert_eq!(created["price_cents"], 96);
    let created_at = created["created_at"].as_str().expect("data de criação");
    assert!(created_at.parse::<DateTime<Utc>>().is_ok());

    let path = format!("/items/{id}");
    assert_eq!(client.json(Method::GET, &path, None, 200).await, created);
    let listed = client.json(Method::GET, "/items", None, 200).await;
    assert!(listed.as_array().unwrap().contains(&created));
    let deleted = client.request(Method::DELETE, &path, None, 204).await;
    assert!(deleted.is_empty());
    assert_eq!(
        client.json(Method::GET, &path, None, 404).await,
        json!({"error":"not_found"})
    );
    assert_eq!(
        client.json(Method::DELETE, &path, None, 404).await,
        json!({"error":"not_found"})
    );
    let listed = client.json(Method::GET, "/items", None, 200).await;
    assert!(
        listed
            .as_array()
            .unwrap()
            .iter()
            .all(|item| item["id"] != id)
    );

    println!("{} requisições HTTP verificadas", client.requests);
}

struct TestClient {
    router: Router,
    requests: usize,
}

impl TestClient {
    async fn request(
        &mut self,
        method: Method,
        path: &str,
        payload: Option<&str>,
        expected: u16,
    ) -> Bytes {
        let request = Request::builder().method(method.clone()).uri(path);
        let request = match payload {
            Some(payload) => request
                .header(CONTENT_TYPE, "application/json")
                .body(Body::from(payload.to_owned())),
            None => request.body(Body::empty()),
        }
        .expect("montar requisição");
        let response = self.router.clone().oneshot(request).await.unwrap();
        let status = response.status();
        let body = response
            .into_body()
            .collect()
            .await
            .expect("ler corpo da resposta")
            .to_bytes();
        assert_eq!(
            status.as_u16(),
            expected,
            "{method} {path}: {}",
            String::from_utf8_lossy(&body)
        );
        self.requests += 1;
        body
    }

    async fn json(
        &mut self,
        method: Method,
        path: &str,
        payload: Option<&str>,
        expected: u16,
    ) -> Value {
        let body = self.request(method, path, payload, expected).await;
        serde_json::from_slice(&body).expect("resposta JSON")
    }
}
