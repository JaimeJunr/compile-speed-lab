package items

import (
	"context"
	"embed"
	"io/fs"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/jackc/pgx/v5/stdlib"
	"github.com/pressly/goose/v3"
)

//go:embed migrations/*.sql
var migrations embed.FS

func Open(ctx context.Context, databaseURL string) (*pgxpool.Pool, error) {
	pool, err := pgxpool.New(ctx, databaseURL)
	if err != nil {
		return nil, err
	}
	if err := migrate(ctx, pool); err != nil {
		pool.Close()
		return nil, err
	}
	return pool, nil
}

func migrate(ctx context.Context, pool *pgxpool.Pool) error {
	// O Goose usa database/sql. O adaptador reaproveita o pool do pgx.
	db := stdlib.OpenDBFromPool(pool)
	defer db.Close()
	files, err := fs.Sub(migrations, "migrations")
	if err != nil {
		return err
	}
	provider, err := goose.NewProvider(goose.DialectPostgres, db, files)
	if err != nil {
		return err
	}
	_, err = provider.Up(ctx)
	return err
}

type Item struct {
	ID         int64     `json:"id"`
	Name       string    `json:"name"`
	PriceCents int32     `json:"price_cents"`
	CreatedAt  time.Time `json:"created_at"`
}

// Consultas escritas à mão no estilo do sqlc.
type DBTX interface {
	Exec(context.Context, string, ...any) (pgconn.CommandTag, error)
	Query(context.Context, string, ...any) (pgx.Rows, error)
	QueryRow(context.Context, string, ...any) pgx.Row
}

type Queries struct {
	db DBTX
}

const createItem = `INSERT INTO items (name, price_cents) VALUES ($1, $2)
RETURNING id, name, price_cents, created_at`

type CreateItemParams struct {
	Name       string
	PriceCents int32
}

func (q Queries) CreateItem(ctx context.Context, arg CreateItemParams) (Item, error) {
	return scanItem(q.db.QueryRow(ctx, createItem, arg.Name, arg.PriceCents))
}

const listItems = `SELECT id, name, price_cents, created_at FROM items ORDER BY id`

func (q Queries) ListItems(ctx context.Context) ([]Item, error) {
	rows, err := q.db.Query(ctx, listItems)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	items := []Item{}
	for rows.Next() {
		item, err := scanItem(rows)
		if err != nil {
			return nil, err
		}
		items = append(items, item)
	}
	return items, rows.Err()
}

const getItem = `SELECT id, name, price_cents, created_at FROM items WHERE id = $1`

func (q Queries) GetItem(ctx context.Context, id int64) (Item, error) {
	return scanItem(q.db.QueryRow(ctx, getItem, id))
}

const deleteItem = `DELETE FROM items WHERE id = $1`

func (q Queries) DeleteItem(ctx context.Context, id int64) (int64, error) {
	tag, err := q.db.Exec(ctx, deleteItem, id)
	return tag.RowsAffected(), err
}

func scanItem(row pgx.Row) (Item, error) {
	var item Item
	err := row.Scan(&item.ID, &item.Name, &item.PriceCents, &item.CreatedAt)
	item.CreatedAt = item.CreatedAt.UTC()
	return item, err
}
