# coach_bridge

The Rust coach for Dart: builds `rust/coach_api` for the phone with [cargokit](https://github.com/irondash/cargokit) and binds it with [flutter_rust_bridge](https://github.com/fzyzcjy/flutter_rust_bridge). Used by Hindsight; not published.

- `lib/src/rust/` is generated. Change `rust/coach_api/src/api/` and [regenerate it](../../docs/building.md#changing-the-rust-api).
- `cargokit/` is a copy.

```sh
(cd ../../rust && cargo build -p coach_api) && flutter test
```
