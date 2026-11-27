(* UART stage 2: the hardware frame sender. Its serial line is decoded the
   way the PC would, and every frame is checked against Frame.encode from
   stage 1 (the answer key). *)

open! Hardcaml
module T = Uart.Frame_tx
module F = Uart.Frame
module Sim = Cyclesim.With_interface (T.I) (T.O)

let setup ?(cycles_per_bit = 2) () =
  let sim = Sim.create (T.create ~cycles_per_bit) in
  let i = Cyclesim.inputs sim and o = Cyclesim.outputs sim in
  i.clear := Bits.vdd;
  Cyclesim.cycle sim;
  i.clear := Bits.gnd;
  sim, i, o

let ready (o : Bits.t ref T.O.t) = Bits.to_int !(o.ready) = 1

(* Put one update on the inputs (one-cycle [valid] pulse). *)
let drive (i : Bits.t ref T.I.t) (f : F.t) =
  let set r v w = r := Bits.of_int ~width:w v in
  let side valid price size = function
    | None -> valid := Bits.gnd; set price 0 32; set size 0 32
    | Some (p, s) -> valid := Bits.vdd; set price p 32; set size s 32
  in
  side i.bid_valid i.bid_price i.bid_size f.bid;
  side i.ask_valid i.ask_price i.ask_size f.ask;
  set i.latency_cycles f.latency 16;
  i.valid := Bits.vdd

(* Run the simulation, recording the tx line. [updates] is a list of
   (cycle, frame) to pulse [valid] at. Runs until idle after the last one. *)
let run ?(cycles_per_bit = 2) updates =
  let sim, i, o = setup ~cycles_per_bit () in
  let line = ref [] in
  let t = ref 0 in
  let pending = ref updates in
  let finished () = !pending = [] && ready o in
  while not (finished () && !t > 0) do
    (match !pending with
     | (at, f) :: rest when at = !t -> drive i f; pending := rest
     | _ -> i.valid := Bits.gnd);
    Cyclesim.cycle sim;
    i.valid := Bits.gnd;
    line := Bits.to_int !(o.tx) :: !line;
    incr t
  done;
  for _ = 1 to 3 do Cyclesim.cycle sim; line := Bits.to_int !(o.tx) :: !line done;
  Array.of_list (List.rev !line), !t

(* Software UART receiver: bytes from the line, sampling mid-bit. *)
let bytes_of_line ~cycles_per_bit line =
  let n = Array.length line in
  let rec go t acc =
    if t >= n then List.rev acc
    else if line.(t) = 0 && (t = 0 || line.(t - 1) = 1) then
      let sample k = line.(t + (k * cycles_per_bit) + (cycles_per_bit / 2)) in
      let byte = List.fold_left (fun a k -> a lor (sample (k + 1) lsl k)) 0 (List.init 8 Fun.id) in
      assert (sample 0 = 0 && sample 9 = 1);
      go (t + (10 * cycles_per_bit)) (byte :: acc)
    else go (t + 1) acc
  in
  go 0 []

(* Group bytes into 20-byte frames. *)
let frames_of_bytes bytes =
  let rec go acc = function
    | [] -> List.rev acc
    | l ->
      let f = Bytes.of_seq (List.to_seq (List.map Char.chr (List.filteri (fun k _ -> k < F.length) l))) in
      go (f :: acc) (List.filteri (fun k _ -> k >= F.length) l)
  in
  go [] bytes

let hex b =
  String.concat " " (List.init (Bytes.length b) (fun i -> Printf.sprintf "%02x" (Bytes.get_uint8 b i)))

let example = { F.seq = 0; bid = Some (999_900, 300); ask = Some (1_000_100, 100); latency = 12 }

let%expect_test "one update -> the exact 20 bytes Frame.encode gives" =
  let line, _ = run [ 0, example ] in
  let frames = frames_of_bytes (bytes_of_line ~cycles_per_bit:2 line) in
  List.iter (fun b -> print_endline (hex b)) frames;
  Printf.printf "matches Frame.encode: %b\n" (frames = [ F.encode example ]);
  [%expect {|
    a5 00 00 0f 41 dc 00 00 01 2c 00 0f 42 a4 00 00 00 64 00 0c
    matches Frame.encode: true
    |}]

let%expect_test "empty sides (bid_valid / ask_valid = 0) are sent as price 0, size 0" =
  let updates =
    [ 0, { F.seq = 0; bid = None; ask = None; latency = 1 }
    ; 500, { F.seq = 1; bid = Some (999_900, 300); ask = None; latency = 2 }
    ; 1000, { F.seq = 2; bid = None; ask = Some (1_000_100, 100); latency = 3 }
    ]
  in
  let line, _ = run updates in
  let frames = frames_of_bytes (bytes_of_line ~cycles_per_bit:2 line) in
  List.iter (fun b ->
    let f = Result.get_ok (F.decode b) in
    Printf.printf "%s  seq %d, bid %s, ask %s\n" (hex b) f.seq
      (if f.bid = None then "empty" else "set") (if f.ask = None then "empty" else "set"))
    frames;
  Printf.printf "all match: %b\n" (frames = List.map (fun (_, f) -> F.encode f) updates);
  [%expect {|
    a5 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 01  seq 0, bid empty, ask empty
    a5 01 00 0f 41 dc 00 00 01 2c 00 00 00 00 00 00 00 00 00 02  seq 1, bid set, ask empty
    a5 02 00 00 00 00 00 00 00 00 00 0f 42 a4 00 00 00 64 00 03  seq 2, bid empty, ask set
    all match: true
    |}]

let%expect_test "300 random updates: every frame matches, sequence wraps at 255" =
  let rng = Random.State.make [| 21 |] in
  let side () =
    if Random.State.int rng 6 = 0 then None
    else Some (Random.State.int rng 0x3FFF_FFFF, 1 + Random.State.int rng 0xFFFF_FFF)
  in
  (* One frame takes 20 bytes x 21 cycles = 420 cycles here (10 bits x 2
     cycles, plus 1 cycle between bytes); send updates further apart. *)
  let updates =
    List.init 300 (fun k ->
      k * 450, { F.seq = k land 0xFF; bid = side (); ask = side (); latency = Random.State.int rng 0x10000 })
  in
  let line, _ = run updates in
  let frames = frames_of_bytes (bytes_of_line ~cycles_per_bit:2 line) in
  let decoded = List.map (fun b -> Result.get_ok (F.decode b)) frames in
  Printf.printf "%d frames; all match Frame.encode: %b; seq of frames 255, 256, 257: %s\n"
    (List.length frames)
    (frames = List.map (fun (_, f) -> F.encode f) updates)
    (String.concat ", " (List.map (fun k -> string_of_int (List.nth decoded k).seq) [ 255; 256; 257 ]));
  [%expect {| 300 frames; all match Frame.encode: true; seq of frames 255, 256, 257: 255, 0, 1 |}]

(* Frames as sent, without sync/seq, for comparing with updates. *)
let payload (f : F.t) = { f with seq = 0 }
let sent_frames line =
  List.map (fun b -> Result.get_ok (F.decode b)) (frames_of_bytes (bytes_of_line ~cycles_per_bit:2 line))

let%expect_test "an update while busy is sent right after the current frame" =
  let second = { example with bid = Some (1, 1); latency = 99 } in
  let line, _ = run [ 0, example; 100, second ] in
  let frames = sent_frames line in
  Printf.printf "%d frames; first = first update: %b; second = second update: %b; seqs: %s\n"
    (List.length frames)
    (payload (List.nth frames 0) = payload example)
    (payload (List.nth frames 1) = payload second)
    (String.concat ", " (List.map (fun (f : F.t) -> string_of_int f.seq) frames));
  [%expect {| 2 frames; first = first update: true; second = second update: true; seqs: 0, 1 |}]

let%expect_test "several updates while busy: only the newest is sent" =
  let u k = { example with bid = Some (999_900 - k, 300 + k); latency = k } in
  let line, _ = run [ 0, u 0; 50, u 1; 100, u 2; 150, u 3; 200, u 4 ] in
  let frames = sent_frames line in
  Printf.printf "5 updates, %d frames sent: latencies %s (updates 1-3 replaced by 4)\n"
    (List.length frames)
    (String.concat ", " (List.map (fun (f : F.t) -> string_of_int f.latency) frames));
  [%expect {| 5 updates, 2 frames sent: latencies 0, 4 (updates 1-3 replaced by 4) |}]

let%expect_test "a burst faster than the UART: the PC always ends on the latest state" =
  let rng = Random.State.make [| 31 |] in
  (* 1,000 updates, one every 50 cycles; a frame takes 420 here. *)
  let updates =
    List.init 1000 (fun k ->
      k * 50,
      { F.seq = 0
      ; bid = Some (Random.State.int rng 0x3FFF_FFFF, 1 + Random.State.int rng 1000)
      ; ask = (if Random.State.bool rng then None else Some (Random.State.int rng 0x3FFF_FFFF, 1 + Random.State.int rng 1000))
      ; latency = k })
  in
  let line, _ = run updates in
  let frames = sent_frames line in
  let latencies = List.map (fun (f : F.t) -> f.latency) frames in
  (* Every frame must be one of the updates (latency = its index), in order,
     with its fields intact, and the last update must be the last frame. *)
  let intact =
    List.for_all (fun (f : F.t) -> payload f = payload (snd (List.nth updates f.latency))) frames
  in
  let in_order = List.sort_uniq compare latencies = latencies in
  let seqs_ok = List.for_all2 (fun (f : F.t) k -> f.seq = k land 0xFF) frames (List.init (List.length frames) Fun.id) in
  Printf.printf "%d frames for 1,000 updates; each intact: %b; in order: %b; seq 0,1,2...: %b; last frame = last update: %b\n"
    (List.length frames) intact in_order seqs_ok (List.nth latencies (List.length latencies - 1) = 999);
  [%expect {| 120 frames for 1,000 updates; each intact: true; in order: true; seq 0,1,2...: true; last frame = last update: true |}]

(* Each byte is 10 bits x 868 cycles, plus 1 cycle before the next byte
   starts (the stop bit runs 10 ns long, which receivers accept): 20 x 8,681
   = 173,620 cycles = 1.736 ms per frame, so about 576 frames/s as in Spec v1. *)
let%expect_test "real speed (868 cycles per bit): one frame = 173,620 cycles = 1.736 ms" =
  let line, cycles = run ~cycles_per_bit:868 [ 0, example ] in
  let frames = frames_of_bytes (bytes_of_line ~cycles_per_bit:868 line) in
  Printf.printf "%d cycles until ready again; frame correct: %b\n" cycles
    (frames = [ F.encode example ]);
  [%expect {| 173621 cycles until ready again; frame correct: true |}]
