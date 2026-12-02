use std::{env, time::Duration};

use chrono::{DateTime, Utc};
use reqwest::{Client, Method, Response, header::CONTENT_TYPE};
use serde_json::{Value, json};
use tokio::net::TcpListener;

#[tokio::test]
async fn http() {
    let Some(database_url) = env::var("DATABASE_URL").ok().filter(|url| !url.is_empty()) else {
        eprintln!("integração com Postgres pulada: DATABASE_URL ausente");
        return;
    };
    let pool = rust_items::open(&database_url)
        .await
        .expect("abrir Postgres");
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("abrir porta");
    let base_url = format!("http://{}", listener.local_addr().unwrap());
    let server = tokio::spawn(async move {
        axum::serve(listener, rust_items::router(pool))
            .await
            .unwrap();
    });
    let mut client = TestClient {
        client: Client::builder()
            .no_proxy()
            .timeout(Duration::from_secs(5))
            .build()
            .unwrap(),
        base_url,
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
    assert!(deleted.bytes().await.unwrap().is_empty());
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
    server.abort();
}

struct TestClient {
    client: Client,
    base_url: String,
    requests: usize,
}

impl TestClient {
    async fn request(
        &mut self,
        method: Method,
        path: &str,
        payload: Option<&str>,
        expected: u16,
    ) -> Response {
        let mut request = self
            .client
            .request(method.clone(), format!("{}{path}", self.base_url));
        if let Some(payload) = payload {
            request = request
                .header(CONTENT_TYPE, "application/json")
                .body(payload.to_owned());
        }
        let response = request.send().await.expect("enviar requisição");
        let status = response.status();
        if status != expected {
            panic!(
                "{method} {path}: HTTP {status}, esperado {expected}: {}",
                response.text().await.unwrap()
            );
        }
        self.requests += 1;
        response
    }

    async fn json(
        &mut self,
        method: Method,
        path: &str,
        payload: Option<&str>,
        expected: u16,
    ) -> Value {
        self.request(method, path, payload, expected)
            .await
            .json()
            .await
            .expect("resposta JSON")
    }
}
