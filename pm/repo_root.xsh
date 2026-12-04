##! Repository discovery shared by package manager commands.
use types

proc current_pm_repo_root() -> Result[Path] {
  var dir = fs.cwd()?

  while true {
    return dir when fp"{dir}/pm.xsh".exists() and fp"{dir}/packages".exists()

    let parent = dir.parent

    return p"" when parent.display() == dir.display()

    dir = parent
  }

  p""
}

proc repo_default_root() -> Result[Path] {
  let root = current_pm_repo_root()?

  if root == "" {
    return Err(types.PmError.Usage("pm repo requires --repo outside a package repository"))
  }

  root
}

## Find the repository required by build execution.
export proc pm_build_repo_root() [fs, error] -> Result[Path, Error] {
  let root = current_pm_repo_root()?

  if root == "" {
    return Err(types.PmError.Usage("pm repo build requires running inside a package repository"))
  }

  root
}

## Resolve an explicit repository path or discover the enclosing complete repository.
export proc pm_resolve_repo_root(raw: Str) [fs, error] -> Result[Path, Error] {
  return repo_default_root()? when raw == ""

  path.absolute(fp"{raw}")?
}
