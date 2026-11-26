(** The 20-byte best bid/ask frame sent over UART (layout from Enes, Nov 25).

    {v
      Byte    Field
      0       sync, always 0xA5
      1       sequence number, wraps at 255
      2-5     bid price
      6-9     bid size
      10-13   ask price
      14-17   ask size
      18-19   latency in cycles
    v}
    All numbers are big-endian. A size of 0 means that side is empty.
    No checksum for now.

    This is plain OCaml: the answer key the hardware frame sender is tested
    against, and what the PC-side reader can use to decode frames.

    ASSUMPTION (confirm with Enes): an empty side also sends price 0. The
    layout only says size 0 means empty. *)

type t =
  { seq : int  (** 0-255 *)
  ; bid : (int * int) option  (** (price, size), or None if no bids *)
  ; ask : (int * int) option
  ; latency : int  (** cycles, 0-65535 *)
  }

val length : int  (** 20 *)
val sync : int  (** 0xA5 *)

(** Raises [Invalid_argument] if a field doesn't fit its bytes, or a side
    has size 0 (that would read back as empty). *)
val encode : t -> bytes

val decode : bytes -> (t, string) result
