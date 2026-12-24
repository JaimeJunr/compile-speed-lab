package pricing

import (
	"errors"
	"strings"
)

var (
	ErrName     = errors.New("invalid_name")
	ErrPrice    = errors.New("invalid_price")
	ErrQuantity = errors.New("invalid_quantity")
)

// Quote normaliza o nome e calcula o preço unitário. O desconto em centavos é arredondado para baixo.
func Quote(name string, priceCents, quantity int32) (string, int32, error) {
	name = strings.TrimSpace(name)
	if name == "" || strings.ContainsRune(name, 0) {
		return "", 0, ErrName
	}
	invalidPrice := priceCents < 1 // EDIT-SERVICE
	if invalidPrice {
		return "", 0, ErrPrice
	}
	if quantity < 1 {
		return "", 0, ErrQuantity
	}

	var discount int64
	switch {
	case quantity >= 10:
		discount = 10
	case quantity >= 5:
		discount = 5
	}
	return name, priceCents - int32(int64(priceCents)*discount/100), nil
}
