##! OxiSH server proof dependencies.
## The client that logs in to the server under proof, the generator of both keys and the target ELF check toolchain.
export const proof_deps = ["oxish-client", "oxish-keygen", "llvm-toolchain"]
