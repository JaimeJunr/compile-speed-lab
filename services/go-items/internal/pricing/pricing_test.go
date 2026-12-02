package pricing

import "testing"

func TestRejectsInvalidNames(t *testing.T) {
	for _, name := range []string{"", " \t", "a\x00b"} {
		checkQuote(t, name, 100, 1, "", 0, ErrName)
	}
}

func TestRejectsInvalidPrices(t *testing.T) {
	for _, price := range []int32{0, -1} {
		checkQuote(t, "Caneta", price, 1, "", 0, ErrPrice)
	}
}

func TestRejectsInvalidQuantities(t *testing.T) {
	for _, quantity := range []int32{0, -1} {
		checkQuote(t, "Caneta", 100, quantity, "", 0, ErrQuantity)
	}
}

func TestPricesByQuantity(t *testing.T) {
	cases := []struct {
		name                  string
		price, quantity, want int32
	}{
		{" Caneta ", 100, 1, 100},
		{"Caneta", 101, 4, 101},
		{"Caneta", 101, 5, 96},
		{"Caneta", 101, 9, 96},
		{"Caneta", 101, 10, 91},
		{"Caneta", 1, 10, 1},
		{"Caneta", 2147483647, 10, 1932735283},
	}
	for _, tc := range cases {
		checkQuote(t, tc.name, tc.price, tc.quantity, "Caneta", tc.want, nil)
	}
}

func checkQuote(t *testing.T, name string, price, quantity int32, wantName string, wantPrice int32, wantErr error) {
	t.Helper()
	gotName, gotPrice, err := Quote(name, price, quantity)
	if gotName != wantName || gotPrice != wantPrice || err != wantErr {
		t.Errorf("Quote(%q, %d, %d) = (%q, %d, %v), esperado (%q, %d, %v)",
			name, price, quantity, gotName, gotPrice, err, wantName, wantPrice, wantErr)
	}
}
