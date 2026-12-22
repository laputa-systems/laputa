##! Whether this host can start KVM guests, for tests that skip without it.

## True when `/dev/kvm` is a device this user can write.
export proc kvm_usable() [process, fs, error] -> Result[Bool, Error] {
  let writable = run.status test -w /dev/kvm > /dev/null 2> /dev/null
  (p"/dev/kvm".kind()? ?? "") == "char" and writable.ok
}
