##! Revision-bound observations of the Mesa LLVM input configurations.
##! This is a narrow source reader, not a CMake evaluator or an ABI qualification.

error LlvmInputError = Invalid(message: Str)

## Explicit values from the consumer recipe and producer cache seed.
export type LlvmFlagComparison = {key: Str, mesa_static: Str, producer: Str, equal: Bool}

## Read exactly one line with the given prefix, rejecting missing or ambiguous input.
export pure llvm_input_line(text: Str, prefix: Str) -> Result[Str, Error] {
  let found = [line.trim() for line in text.lines() if line.trim().starts_with(prefix)]
  if found.len() != 1 {
    return Err(LlvmInputError.Invalid(message: f"expected one line starting {prefix}, found {found.len()}"))
  }
  Ok(found[0])
}

## Read a single-line CMake cache seed. This does not evaluate CMake.
export pure llvm_cache_value(text: Str, key: Str) -> Result[Str, Error] {
  let prefix = f"set({key} "
  let line = llvm_input_line(text, prefix)?
  let parts = line.split(" CACHE ")
  if parts.len() != 2 {
    return Err(LlvmInputError.Invalid(message: f"unsupported cache declaration for {key}"))
  }
  if parts[1] != "BOOL \"\")" and parts[1] != "STRING \"\")" {
    return Err(LlvmInputError.Invalid(message: f"unsupported cache type or suffix for {key}"))
  }
  let value = parts[0].replace(prefix, with: "").trim()
  if value == "" {
    return Err(LlvmInputError.Invalid(message: f"missing cache value for {key}"))
  }
  if value.starts_with("\"") {
    let quoted = value.split("\"")
    if quoted.len() != 3 or quoted[0] != "" or quoted[2] != "" {
      return Err(LlvmInputError.Invalid(message: f"unsupported quoted cache value for {key}"))
    }
    return Ok(quoted[1])
  }
  Ok(value)
}

## Read a literal LLVM option from the llvm-static recipe's argv list.
export pure llvm_recipe_value(text: Str, key: Str) -> Result[Str, Error] {
  let prefix = f"\"-D{key}="
  let line = llvm_input_line(text, prefix)?
  let parts = line.split("\"")
  if parts.len() != 3 or parts[0] != "" or parts[2] != "," {
    return Err(LlvmInputError.Invalid(message: f"unsupported recipe option for {key}"))
  }
  Ok(parts[1].replace(f"-D{key}=", with: ""))
}

## Compare explicit flags without treating unmentioned or defaulted settings as equal.
export pure llvm_flag_comparison(recipe: Str, cache: Str, key: Str) -> Result[LlvmFlagComparison, Error] {
  let mesa_static = llvm_recipe_value(recipe, key)?
  let producer = llvm_cache_value(cache, key)?
  Ok({key: key, mesa_static: mesa_static, producer: producer, equal: mesa_static == producer})
}

## Require a literal source line and return it as evidence; never infer defaults.
export pure llvm_require_line(text: Str, line: Str) -> Result[Str, Error] {
  let found = [candidate.trim() for candidate in text.lines() if candidate.trim() == line]
  if found.len() != 1 {
    return Err(LlvmInputError.Invalid(message: f"expected exactly one source line {line}, found {found.len()}"))
  }
  Ok(found[0])
}
