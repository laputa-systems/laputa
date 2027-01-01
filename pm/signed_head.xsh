##! Signed heads: one file that says what is current, signed by a release key that an offline root key names.

## A head, statement or key the reader refuses. `Older` is a sound head that this reader has gone past, so another copy may still be current.
export error HeadError = Refused(message: Str) | Older(message: Str)

## A public key and its algorithm, in base64.
export type PublicKey = {algorithm: Str, key: Str}

## A signature by the key with public half KEY.
export type Signature = {algorithm: Str, key: Str, signature: Str}

## Exact text and the signatures over it.
export type Signed = {text: Str, signatures: List[Signature]}

## What a root key signs: from EPOCH on, RELEASE_KEY signs the heads of REPOSITORY.
export type KeyStatement = {format: Str, repository: Str, epoch: Int, release_key: PublicKey}

## What every head says about itself.
export type HeadLabel = {format: Str, repository: Str, name: Str, arch: Str, epoch: Int, serial: Int, issued_at: Int, expires_at: Int}

## The newest head a reader accepted under one name. TIME_FLOOR is the latest issue time it has seen.
export type AcceptedHead = {epoch: Int, serial: Int, release_key: PublicKey, payload_sha256: Str, time_floor: Int}

## Which head a reader wants, and what it trusts.
export type HeadExpectation = {format: Str, repository: Str, name: Str, arch: Str, roots: List[PublicKey], accepted: AcceptedHead?, now: Int}

## A verified head: its label, the payload for the caller to decode, and what to remember.
export type VerifiedHead = {label: HeadLabel, payload: Str, statement: Signed, accepted: AcceptedHead}

type Envelope = {statement: Signed, payload: Signed}

## The largest head.
export const head_limit = 64KiB
## The longest a head may be valid, in seconds.
export const validity_limit = 7776000
const statement_format = "laputa-key-statement-1"
const ed25519 = "ed25519"

pure refuse(message: Str) -> Error {
  HeadError.Refused(message)
}

## The public half of the Ed25519 SEED.
export proc public_key(seed: Bytes) [error] -> Result[PublicKey, Error] {
  PublicKey(algorithm: ed25519, key: crypto.ed25519_public(seed)?.base64())
}

proc sign(text: Str, seed: Bytes) -> Result[Signature, Error] {
  let public = public_key(seed)?
  Signature(algorithm: public.algorithm, key: public.key, signature: crypto.ed25519_sign(seed, bytes.from_text(text))?.base64())
}

# Whether one of KEYS signed. A signature by another key or in another algorithm is passed over, so a head can carry both while keys change.
proc signed_by(signed: Signed, keys: List[PublicKey]) -> Result[Bool, Error] {
  for signature in signed.signatures {
    let key = PublicKey(algorithm: signature.algorithm, key: signature.key)
    continue unless signature.algorithm == ed25519 and key in keys
    if let Ok(valid) = crypto.ed25519_verify(bytes.from_text(signed.text), signature.key.base64_decode()?, signature.signature.base64_decode()?) {
      return true when valid
    }
  }
  false
}

## Name RELEASE_KEY as the signer of REPOSITORY's heads from EPOCH on, signed with a root key's seed.
export proc sign_statement(repository: Str, epoch: Int, release_key: PublicKey, root_seed: Bytes) [error] -> Result[Signed, Error] {
  guard epoch > 0 else { return Err(refuse("a key epoch starts at 1")) }
  let text = json.encode(KeyStatement(format: statement_format, repository:, epoch:, release_key:))?
  Signed(text:, signatures: [sign(text, root_seed)?])
}

## The statement in SIGNED, which one of ROOTS has signed for REPOSITORY.
export proc open_statement(signed: Signed, repository: Str, roots: List[PublicKey]) [error] -> Result[KeyStatement, Error] {
  guard signed_by(signed, roots)? else { return Err(refuse("no root key of this system signed the release key")) }
  let statement = json.decode(signed.text)?.require(KeyStatement)?
  guard statement.format == statement_format and statement.repository == repository and statement.epoch > 0 else {
    return Err(refuse("the statement about the release key is for something else"))
  }
  statement
}

## The bytes of a head with PAYLOAD, signed with the release key that STATEMENT names.
export proc seal(statement: Signed, payload: Str, release_seed: Bytes) [error] -> Result[Bytes, Error] {
  let sealed = bytes.from_text(f"{json.encode(Envelope(statement:, payload: Signed(text: payload, signatures: [sign(payload, release_seed)?])))?}\n")
  guard sealed.len() <= head_limit else { return Err(refuse(f"a head has at most {head_limit} bytes and this one has {sealed.len()}")) }
  sealed
}

pure check_label(label: HeadLabel, statement: KeyStatement, expected: HeadExpectation) -> Result[Unit, Error] {
  guard label.format == expected.format and label.repository == expected.repository and label.name == expected.name and label.arch == expected.arch else {
    return Err(refuse(f"this is not the {expected.name} head for {expected.arch}"))
  }
  guard label.epoch == statement.epoch and label.serial > 0 else { return Err(refuse("the head does not belong to its key epoch")) }
  guard label.issued_at > 0 and label.expires_at > label.issued_at and label.expires_at - label.issued_at <= validity_limit else {
    return Err(refuse("the head is valid for longer than 90 days, or never"))
  }
  guard expected.now >= label.issued_at else { return Err(refuse("the head was issued after the time on this machine's clock")) }
  guard expected.now < label.expires_at else { return Err(refuse("the head has expired")) }
  Ok()
}

pure check_order(accepted: AcceptedHead, found: AcceptedHead, now: Int) -> Result[Unit, Error] {
  guard now >= accepted.time_floor else { return Err(refuse("this machine's clock is behind the last head it accepted")) }
  return Err(HeadError.Older("the head has an older key epoch than the one accepted before")) when found.epoch < accepted.epoch
  return Ok() when found.epoch > accepted.epoch
  guard found.release_key == accepted.release_key else { return Err(refuse("two release keys claim the same key epoch")) }
  return Err(HeadError.Older("the head is older than the one accepted before")) when found.serial < accepted.serial
  guard found.serial > accepted.serial or found.payload_sha256 == accepted.payload_sha256 else {
    return Err(refuse("two different heads have the same serial"))
  }
  Ok()
}

## When the head in DATA says it was issued. Nothing is verified.
export proc issue_time(data: Bytes) [error] -> Result[Int, Error] {
  json.decode(json.decode(data as Str)?.require(Envelope)?.payload.text)?.require(HeadLabel)?.issued_at
}

## Verify the head in DATA. The caller decodes the payload and stores the returned acceptance before it acts on it.
export proc open_head(data: Bytes, expected: HeadExpectation) [error] -> Result[VerifiedHead, Error] {
  guard data.len() <= head_limit else { return Err(refuse(f"a head has at most {head_limit} bytes")) }
  let envelope = json.decode(data as Str)?.require(Envelope)?
  let statement = open_statement(envelope.statement, expected.repository, expected.roots)?
  guard signed_by(envelope.payload, [statement.release_key])? else { return Err(refuse("the release key did not sign this head")) }
  let payload = envelope.payload.text
  let label = json.decode(payload)?.require(HeadLabel)?
  check_label(label, statement, expected)?
  let floor = if let accepted = expected.accepted { accepted.time_floor } else { 0 }
  let found = AcceptedHead(
    epoch: label.epoch,
    serial: label.serial,
    release_key: statement.release_key,
    payload_sha256: bytes.from_text(payload).sha256().hex(),
    time_floor: if label.issued_at > floor { label.issued_at } else { floor },
  )
  if let accepted = expected.accepted { check_order(accepted, found, expected.now)? }
  VerifiedHead(label:, payload:, statement: envelope.statement, accepted: found)
}
