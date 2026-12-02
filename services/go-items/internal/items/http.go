package items

import (
	"encoding/json"
	"errors"
	"io"
	"log"
	"mime"
	"net/http"
	"strconv"
	"strings"

	"github.com/JaimeJunr/compile-speed-lab/services/go-items/internal/pricing"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

type handler struct {
	pool    *pgxpool.Pool
	queries Queries
}

func Handler(pool *pgxpool.Pool) http.Handler {
	h := handler{pool: pool, queries: Queries{db: pool}}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /health", h.health)
	mux.HandleFunc("POST /items", h.create)
	mux.HandleFunc("GET /items", h.list)
	mux.HandleFunc("GET /items/{id}", h.get)
	mux.HandleFunc("DELETE /items/{id}", h.delete)
	return mux
}

func (h handler) health(w http.ResponseWriter, r *http.Request) {
	if err := h.pool.Ping(r.Context()); err != nil {
		log.Printf("health: %v", err)
		writeError(w, http.StatusServiceUnavailable, "database_unavailable")
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}

type createItemRequest struct {
	Name       *string `json:"name"`
	PriceCents *int32  `json:"price_cents"`
	Quantity   *int32  `json:"quantity"`
}

func (h handler) create(w http.ResponseWriter, r *http.Request) {
	mediaType, _, _ := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if mediaType != "application/json" &&
		!(strings.HasPrefix(mediaType, "application/") && strings.HasSuffix(mediaType, "+json")) {
		writeError(w, http.StatusBadRequest, "invalid_json")
		return
	}
	var input createItemRequest
	decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 2<<20))
	if err := decoder.Decode(&input); err != nil || input.Name == nil || input.PriceCents == nil ||
		decoder.Decode(new(json.RawMessage)) != io.EOF {
		writeError(w, http.StatusBadRequest, "invalid_json")
		return
	}

	var quantity int32 = 1
	if input.Quantity != nil {
		quantity = *input.Quantity
	}
	name, price, err := pricing.Quote(*input.Name, *input.PriceCents, quantity)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	item, err := h.queries.CreateItem(r.Context(), CreateItemParams{Name: name, PriceCents: price})
	if err != nil {
		writeDatabaseError(w, err)
		return
	}
	writeJSON(w, http.StatusCreated, item)
}

func (h handler) list(w http.ResponseWriter, r *http.Request) {
	items, err := h.queries.ListItems(r.Context())
	if err != nil {
		writeDatabaseError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, items)
}

func (h handler) get(w http.ResponseWriter, r *http.Request) {
	id, ok := itemID(w, r)
	if !ok {
		return
	}
	item, err := h.queries.GetItem(r.Context(), id)
	switch {
	case errors.Is(err, pgx.ErrNoRows):
		writeError(w, http.StatusNotFound, "not_found")
	case err != nil:
		writeDatabaseError(w, err)
	default:
		writeJSON(w, http.StatusOK, item)
	}
}

func (h handler) delete(w http.ResponseWriter, r *http.Request) {
	id, ok := itemID(w, r)
	if !ok {
		return
	}
	deleted, err := h.queries.DeleteItem(r.Context(), id)
	switch {
	case err != nil:
		writeDatabaseError(w, err)
	case deleted == 0:
		writeError(w, http.StatusNotFound, "not_found")
	default:
		w.WriteHeader(http.StatusNoContent)
	}
}

func itemID(w http.ResponseWriter, r *http.Request) (int64, bool) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id <= 0 {
		writeError(w, http.StatusBadRequest, "invalid_id")
		return 0, false
	}
	return id, true
}

func writeJSON(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	if err := json.NewEncoder(w).Encode(body); err != nil {
		log.Printf("json: %v", err)
	}
}

func writeError(w http.ResponseWriter, status int, code string) {
	writeJSON(w, status, map[string]string{"error": code})
}

func writeDatabaseError(w http.ResponseWriter, err error) {
	log.Printf("database: %v", err)
	writeError(w, http.StatusInternalServerError, "database_error")
}
