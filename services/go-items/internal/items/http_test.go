package items

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestHTTP(t *testing.T) {
	databaseURL := os.Getenv("DATABASE_URL")
	if databaseURL == "" {
		t.Skip("integração com Postgres pulada: DATABASE_URL ausente")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	pool, err := Open(ctx, databaseURL)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	server := httptest.NewServer(Handler(pool))
	defer server.Close()
	client := server.Client()
	client.Timeout = 5 * time.Second

	requests := 0
	request := func(method, path, payload string, wantStatus int) []byte {
		t.Helper()
		req, err := http.NewRequestWithContext(ctx, method, server.URL+path, strings.NewReader(payload))
		if err != nil {
			t.Fatal(err)
		}
		if payload != "" {
			req.Header.Set("Content-Type", "application/json")
		}
		resp, err := client.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		body, err := io.ReadAll(resp.Body)
		if err != nil {
			t.Fatal(err)
		}
		if resp.StatusCode != wantStatus {
			t.Fatalf("%s %s: HTTP %d, esperado %d: %s", method, path, resp.StatusCode, wantStatus, body)
		}
		requests++
		return body
	}
	checkJSON := func(body []byte, key, want string) {
		t.Helper()
		var got map[string]string
		decode(t, body, &got)
		if len(got) != 1 || got[key] != want {
			t.Fatalf("JSON %s: esperado %s=%s", body, key, want)
		}
	}

	checkJSON(request("GET", "/health", "", 200), "status", "ok")
	for _, tc := range []struct {
		body, code string
	}{
		{`{`, "invalid_json"},
		{`{"name":"Caneta"}`, "invalid_json"},
		{`{"name":"  ","price_cents":101}`, "invalid_name"},
		{`{"name":"Caneta","price_cents":0}`, "invalid_price"},
		{`{"name":"Caneta","price_cents":101,"quantity":0}`, "invalid_quantity"},
	} {
		checkJSON(request("POST", "/items", tc.body, 400), "error", tc.code)
	}
	checkJSON(request("GET", "/items/abc", "", 400), "error", "invalid_id")

	var created Item
	decode(t, request("POST", "/items", `{"name":" Caneta ","price_cents":101,"quantity":5}`, 201), &created)
	if created.ID <= 0 || created.Name != "Caneta" || created.PriceCents != 96 || created.CreatedAt.IsZero() {
		t.Fatalf("item inesperado: %+v", created)
	}

	path := fmt.Sprintf("/items/%d", created.ID)
	var fetched Item
	decode(t, request("GET", path, "", 200), &fetched)
	if fetched != created {
		t.Fatalf("GET retornou %+v, esperado %+v", fetched, created)
	}
	var listed []Item
	decode(t, request("GET", "/items", "", 200), &listed)
	if !slices.Contains(listed, created) {
		t.Fatalf("item criado ausente em %+v", listed)
	}
	if body := request("DELETE", path, "", 204); len(body) != 0 {
		t.Fatalf("DELETE retornou corpo: %s", body)
	}
	checkJSON(request("GET", path, "", 404), "error", "not_found")
	checkJSON(request("DELETE", path, "", 404), "error", "not_found")
	decode(t, request("GET", "/items", "", 200), &listed)
	if listed == nil || slices.ContainsFunc(listed, func(item Item) bool { return item.ID == created.ID }) {
		t.Fatalf("lista inválida depois da exclusão: %+v", listed)
	}
	t.Logf("%d requisições HTTP verificadas", requests)
}

func decode(t *testing.T, body []byte, target any) {
	t.Helper()
	if err := json.Unmarshal(body, target); err != nil {
		t.Fatalf("JSON inválido %q: %v", body, err)
	}
}
