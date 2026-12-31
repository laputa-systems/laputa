##! Adds the sound of programs that open the sound card themselves to the desktop's mix.
use speaker

const CUSHION = speaker.PERIOD * speaker.FRAME_BYTES
const MOST = CUSHION * 8

## What one program adds to a block of the mix, and what it sent beyond that.
export type Share = {block: Bytes, held: Bytes}

## The silence that goes ahead of a program's sound, so that its next sound is here before the mix needs it.
export pure cushion() -> Result[Bytes, Error] {
  bytes.zero(CUSHION)
}

## Take SIZE bytes for the mix from what a program sent. While it is PLAYING and sent too little, the mix waits for it in silence.
export pure share(held: Bytes, size: Int, playing: Bool) -> Result[Share, Error] {
  guard held.len() >= size else {
    return Ok(Share(block: bytes.zero(size)?, held:)) when playing
    return Ok(Share(block: bytes.concat([held, bytes.zero(size - held.len())?]), held: b""))
  }
  let rest = held[size..]
  Ok(Share(block: held[..size], held: if rest.len() > MOST { rest[rest.len() - CUSHION..] } else { rest }))
}
