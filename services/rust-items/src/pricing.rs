use thiserror::Error;

#[derive(Debug, Error, PartialEq)]
pub(crate) enum PricingError {
    #[error("invalid_name")]
    Name,
    #[error("invalid_price")]
    Price,
    #[error("invalid_quantity")]
    Quantity,
}

// Normaliza o nome e calcula o preço unitário. O desconto em centavos é arredondado para baixo.
pub(crate) fn quote(
    name: &str,
    price_cents: i32,
    quantity: i32,
) -> Result<(&str, i32), PricingError> {
    let name = name.trim();
    if name.is_empty() || name.contains('\0') {
        return Err(PricingError::Name);
    }
    let invalid_price = price_cents < 1; // EDIT-SERVICE
    if invalid_price {
        return Err(PricingError::Price);
    }
    if quantity < 1 {
        return Err(PricingError::Quantity);
    }

    let discount = match quantity {
        10.. => 10,
        5.. => 5,
        _ => 0,
    };
    Ok((
        name,
        price_cents - (i64::from(price_cents) * discount / 100) as i32,
    ))
}

#[cfg(test)]
mod tests {
    use super::{PricingError, quote};

    #[test]
    fn rejects_invalid_names() {
        for name in ["", " \t", "a\0b"] {
            assert_eq!(quote(name, 100, 1), Err(PricingError::Name), "{name:?}");
        }
    }

    #[test]
    fn rejects_invalid_prices() {
        for price in [0, -1] {
            assert_eq!(
                quote("Caneta", price, 1),
                Err(PricingError::Price),
                "{price}"
            );
        }
    }

    #[test]
    fn rejects_invalid_quantities() {
        for quantity in [0, -1] {
            assert_eq!(
                quote("Caneta", 100, quantity),
                Err(PricingError::Quantity),
                "{quantity}"
            );
        }
    }

    #[test]
    fn prices_by_quantity() {
        let cases = [
            (" Caneta ", 100, 1, 100),
            ("Caneta", 101, 4, 101),
            ("Caneta", 101, 5, 96),
            ("Caneta", 101, 9, 96),
            ("Caneta", 101, 10, 91),
            ("Caneta", 1, 10, 1),
            ("Caneta", i32::MAX, 10, 1932735283),
        ];
        for (name, price, quantity, expected) in cases {
            assert_eq!(
                quote(name, price, quantity),
                Ok(("Caneta", expected)),
                "{price} × {quantity}"
            );
        }
    }
}
