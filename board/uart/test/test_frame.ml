(* The 20-byte frame layout from Enes (Nov 25), in plain OCaml. *)

module F = Uart.Frame

let hex b =
  String.concat " " (List.init (Bytes.length b) (fun i -> Printf.sprintf "%02x" (Bytes.get_uint8 b i)))

let%expect_test "byte layout: bid $99.99 x 300, ask $100.01 x 100, seq 7, latency 12 cycles" =
  let f = { F.seq = 7; bid = Some (999_900, 300); ask = Some (1_000_100, 100); latency = 12 } in
  let b = F.encode f in
  Printf.printf "%d bytes\n" (Bytes.length b);
  Printf.printf "sync     %s\n" (hex (Bytes.sub b 0 1));
  Printf.printf "seq      %s\n" (hex (Bytes.sub b 1 1));
  Printf.printf "bid      %s | %s\n" (hex (Bytes.sub b 2 4)) (hex (Bytes.sub b 6 4));
  Printf.printf "ask      %s | %s\n" (hex (Bytes.sub b 10 4)) (hex (Bytes.sub b 14 4));
  Printf.printf "latency  %s\n" (hex (Bytes.sub b 18 2));
  [%expect {|
    20 bytes
    sync     a5
    seq      07
    bid      00 0f 41 dc | 00 00 01 2c
    ask      00 0f 42 a4 | 00 00 00 64
    latency  00 0c
    |}]

let%expect_test "empty sides send price 0 and size 0, and decode back as empty" =
  let show f =
    let b = F.encode f in
    let back = Result.get_ok (F.decode b) in
    Printf.printf "%s  round trip: %b\n" (hex b) (back = f)
  in
  show { F.seq = 0; bid = None; ask = None; latency = 0 };
  show { F.seq = 1; bid = Some (999_900, 300); ask = None; latency = 5 };
  show { F.seq = 2; bid = None; ask = Some (1_000_100, 100); latency = 5 };
  [%expect {|
    a5 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00  round trip: true
    a5 01 00 0f 41 dc 00 00 01 2c 00 00 00 00 00 00 00 00 00 05  round trip: true
    a5 02 00 00 00 00 00 00 00 00 00 0f 42 a4 00 00 00 64 00 05  round trip: true
    |}]

let%expect_test "largest values fit" =
  let f = { F.seq = 255; bid = Some (0xFFFF_FFFF, 0xFFFF_FFFF); ask = Some (0xFFFF_FFFF, 1); latency = 0xFFFF } in
  let b = F.encode f in
  Printf.printf "%s\nround trip: %b\n" (hex b) (F.decode b = Ok f);
  [%expect {|
    a5 ff ff ff ff ff ff ff ff ff ff ff ff ff 00 00 00 01 ff ff
    round trip: true
    |}]

let%expect_test "random frames round-trip" =
  let rng = Random.State.make [| 11 |] in
  let side () =
    if Random.State.int rng 5 = 0 then None
    else Some (Random.State.int rng 0x3FFF_FFFF * 4 land 0xFFFF_FFFF, 1 + Random.State.int rng 0xFFFF_FFF)
  in
  let bad = ref 0 in
  for _ = 1 to 10_000 do
    let f =
      { F.seq = Random.State.int rng 256; bid = side (); ask = side ()
      ; latency = Random.State.int rng 0x10000 }
    in
    if F.decode (F.encode f) <> Ok f then incr bad
  done;
  Printf.printf "10,000 random frames: %d round-trip failures\n" !bad;
  [%expect {| 10,000 random frames: 0 round-trip failures |}]

let%expect_test "bad input is rejected" =
  let show_encode f =
    match F.encode f with
    | _ -> print_endline "encoded"
    | exception Invalid_argument e -> print_endline e
  in
  show_encode { F.seq = 256; bid = None; ask = None; latency = 0 };
  show_encode { F.seq = 0; bid = None; ask = None; latency = 65_536 };
  show_encode { F.seq = 0; bid = Some (100, 0); ask = None; latency = 0 };
  let show_decode b =
    match F.decode b with Ok _ -> print_endline "decoded" | Error e -> print_endline ("error: " ^ e)
  in
  show_decode (Bytes.make 19 '\000');
  show_decode (Bytes.make 20 '\000');
  [%expect {|
    Frame.encode: seq = 256 doesn't fit (max 255)
    Frame.encode: latency = 65536 doesn't fit (max 65535)
    Frame.encode: bid size 0 would read back as empty
    error: expected 20 bytes, got 19
    error: bad sync byte 0x00
    |}]
