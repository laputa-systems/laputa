##! Discovery metadata installed by native SDK packages for external consumers.

## Compatibility of the pinned library with a consumer's requested SDK version.
export enum Compatibility { AnyNewer, SameMajor, SameMinor }

## Vulkan SDK tags append an SDK revision to the three-part API version.
export pure vulkan_version(sdk: Str) -> Str {
  let parts = sdk.split(".")
  f"{parts[0]}.{parts[1]}.{parts[2]}"
}

## Encode the supported version interval and pointer size in an installed SDK version file.
export proc install_version(path: Path, version: Str, compatibility: Compatibility, headers_only = false) [fs, error] {
  let components = version.split(".")
  let major = components[0].parse_int_decimal()?
  let minor = components[1].parse_int_decimal()?
  let floor = match compatibility {
    AnyNewer => "0"
    SameMajor => f"{major}"
    SameMinor => f"{major}.{minor}"
  }
  let limit = match compatibility {
    AnyNewer => ""
    SameMajor => f"{major + 1}"
    SameMinor => f"{major}.{minor + 1}"
  }
  let sdk = r"""set(PACKAGE_VERSION "@version@")
set(PACKAGE_VERSION_COMPATIBLE FALSE)
if(NOT PACKAGE_FIND_VERSION VERSION_LESS "@floor@" AND NOT PACKAGE_VERSION VERSION_LESS PACKAGE_FIND_VERSION)
  if(NOT PACKAGE_FIND_VERSION_RANGE)
    set(PACKAGE_VERSION_COMPATIBLE TRUE)
    if(PACKAGE_FIND_VERSION STREQUAL PACKAGE_VERSION)
      set(PACKAGE_VERSION_EXACT TRUE)
    endif()
  elseif(PACKAGE_FIND_VERSION_RANGE_MAX STREQUAL "INCLUDE")
    if(NOT PACKAGE_FIND_VERSION_MAX VERSION_LESS PACKAGE_VERSION AND
       ("@limit@" STREQUAL "" OR PACKAGE_FIND_VERSION_MAX VERSION_LESS "@limit@"))
      set(PACKAGE_VERSION_COMPATIBLE TRUE)
    endif()
  elseif(PACKAGE_VERSION VERSION_LESS PACKAGE_FIND_VERSION_MAX AND
         ("@limit@" STREQUAL "" OR NOT PACKAGE_FIND_VERSION_MAX VERSION_GREATER "@limit@"))
    set(PACKAGE_VERSION_COMPATIBLE TRUE)
  endif()
endif()
""".replace("@version@", with: version).replace("@floor@", with: floor).replace("@limit@", with: limit)
  let pointer_check = r"""if(CMAKE_SIZEOF_VOID_P AND NOT CMAKE_SIZEOF_VOID_P STREQUAL "8")
  set(PACKAGE_VERSION "${PACKAGE_VERSION} (64bit)")
  set(PACKAGE_VERSION_UNSUITABLE TRUE)
endif()
"""
  path.write(if headers_only { sdk } else { sdk + pointer_check })
}
