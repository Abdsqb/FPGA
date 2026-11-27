(* UART frame sender: turns one best bid/ask update into the 20-byte frame
   (layout in frame.mli) and sends it byte by byte through Uart_tx.

   Inputs are Spec v1's "Order book -> output" signals, so the hardware
   order book can connect straight to it:
     valid (one cycle when the top of book changes), bid_valid, bid_price,
     bid_size, ask_valid, ask_price, ask_size, latency_cycles[15:0].

   An empty side (bid_valid or ask_valid = 0) is sent as price 0, size 0
   (size 0 = empty, per Enes's layout; price 0 is our ASSUMPTION, see
   frame.mli).

   Timing: each byte is 10 bits, then 1 extra cycle before the next byte
   (the byte sender takes a new byte the cycle after the stop bit ends). At
   868 cycles per bit a frame takes 20 x 8,681 = 173,620 cycles = 1.736 ms.

   The sequence number starts at 0 after reset and goes up by 1 for every
   frame sent, wrapping at 255.

   Stage 2: an update that arrives while a frame is still being sent
   ([ready] = 0) is ignored. Spec v1 says to keep the newest one instead;
   that is stage 3. *)
open! Hardcaml
open Signal

module I = struct
  type 'a t =
    { clock : 'a
    ; clear : 'a
    ; valid : 'a
    ; bid_valid : 'a
    ; bid_price : 'a [@bits 32]
    ; bid_size : 'a [@bits 32]
    ; ask_valid : 'a
    ; ask_price : 'a [@bits 32]
    ; ask_size : 'a [@bits 32]
    ; latency_cycles : 'a [@bits 16]
    }
  [@@deriving hardcaml]
end

module O = struct
  type 'a t =
    { tx : 'a  (** the serial line *)
    ; ready : 'a  (** 1 = idle; an update now will be sent *)
    }
  [@@deriving hardcaml]
end

let frame_bytes = 20

let create ?cycles_per_bit (i : _ I.t) : _ O.t =
  let open Always in
  let spec = Reg_spec.create ~clock:i.clock ~clear:i.clear () in
  (* The frame still to send; its next byte is in the top 8 bits. *)
  let frame = Variable.reg spec ~width:(8 * frame_bytes) in
  let bytes_left = Variable.reg spec ~width:5 in
  let seq = Variable.reg spec ~width:8 in
  (* The byte sender. Its [start] and [data] come from the frame register;
     a wire lets us use its [ready] before its inputs are built. *)
  let byte_ready = wire 1 in
  let sending = bytes_left.value <>:. 0 in
  let start = sending &: byte_ready in
  let byte =
    Uart_tx.create ?cycles_per_bit
      { Uart_tx.I.clock = i.clock
      ; clear = i.clear
      ; data = select frame.value ((8 * frame_bytes) - 1) ((8 * frame_bytes) - 8)
      ; start
      }
  in
  byte_ready <== byte.ready;
  let ready = ~:sending &: byte.ready in
  let side valid price size =
    mux2 valid price (zero 32), mux2 valid size (zero 32)
  in
  let bid_price, bid_size = side i.bid_valid i.bid_price i.bid_size in
  let ask_price, ask_size = side i.ask_valid i.ask_price i.ask_size in
  compile
    [ if_ (ready &: i.valid)
        [ frame
          <-- concat_msb
                [ of_int ~width:8 Frame.sync
                ; seq.value
                ; bid_price
                ; bid_size
                ; ask_price
                ; ask_size
                ; i.latency_cycles
                ]
        ; bytes_left <--. frame_bytes
        ; seq <-- seq.value +:. 1
        ]
        [ when_ start
            [ (* this byte is on its way: move the next one to the top *)
              frame <-- sll frame.value 8
            ; bytes_left <-- bytes_left.value -:. 1
            ]
        ]
    ];
  { O.tx = byte.tx; ready }
