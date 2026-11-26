type t =
  { seq : int
  ; bid : (int * int) option
  ; ask : (int * int) option
  ; latency : int
  }

let length = 20
let sync = 0xA5

let check name v max =
  if v < 0 || v > max then
    invalid_arg (Printf.sprintf "Frame.encode: %s = %d doesn't fit (max %d)" name v max)

let u32_max = 0xFFFF_FFFF

let set_u32 b off v = Bytes.set_int32_be b off (Int32.of_int v)
let get_u32 b off = Int32.to_int (Bytes.get_int32_be b off) land u32_max

(* A side's (price, size), or (0, 0) when empty. *)
let side name = function
  | None -> 0, 0
  | Some (price, size) ->
    check (name ^ " price") price u32_max;
    check (name ^ " size") size u32_max;
    if size = 0 then invalid_arg ("Frame.encode: " ^ name ^ " size 0 would read back as empty");
    price, size

let encode t =
  check "seq" t.seq 255;
  check "latency" t.latency 0xFFFF;
  let bid_price, bid_size = side "bid" t.bid in
  let ask_price, ask_size = side "ask" t.ask in
  let b = Bytes.make length '\000' in
  Bytes.set_uint8 b 0 sync;
  Bytes.set_uint8 b 1 t.seq;
  set_u32 b 2 bid_price;
  set_u32 b 6 bid_size;
  set_u32 b 10 ask_price;
  set_u32 b 14 ask_size;
  Bytes.set_uint16_be b 18 t.latency;
  b

let decode b =
  if Bytes.length b <> length then
    Error (Printf.sprintf "expected %d bytes, got %d" length (Bytes.length b))
  else if Bytes.get_uint8 b 0 <> sync then
    Error (Printf.sprintf "bad sync byte 0x%02X" (Bytes.get_uint8 b 0))
  else
    let side price_off size_off =
      match get_u32 b size_off with
      | 0 -> None
      | size -> Some (get_u32 b price_off, size)
    in
    Ok
      { seq = Bytes.get_uint8 b 1
      ; bid = side 2 6
      ; ask = side 10 14
      ; latency = Bytes.get_uint16_be b 18
      }
