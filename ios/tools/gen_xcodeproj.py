#!/usr/bin/env python3
"""Deterministic generator for MiniPlayer.xcodeproj from tools/xcodeproj_spec.json."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import re
import sys

BARE_RE = re.compile(r"^[A-Za-z0-9_./$]+$")


def oid(namespace: str) -> str:
  """Deterministic 24-char uppercase hex PBX object identifier."""
  return hashlib.sha256(namespace.encode("utf-8")).hexdigest()[:24].upper()


def q(val: str) -> str:
  if BARE_RE.match(val):
    return val
  escaped = (
      val.replace("\\", "\\\\")
      .replace('"', '\\"')
      .replace("\n", "\\n")
  )
  return f'"{escaped}"'


def fmt_value(val, indent: int = 0) -> str:
  pad = "\t" * indent
  if isinstance(val, str):
    return q(val)
  if isinstance(val, int):
    return str(val)
  if isinstance(val, list):
    if not val:
      return "(\n" + pad + ")"
    lines = ["("]
    for item in val:
      lines.append(f"{pad}\t{fmt_value(item, indent + 1)},")
    lines.append(f"{pad})")
    return "\n".join(lines)
  if isinstance(val, dict):
    lines = ["{"]
    for k in sorted(val.keys()):
      lines.append(f"{pad}\t{q(k)} = {fmt_value(val[k], indent + 1)};")
    lines.append(f"{pad}}}")
    return "\n".join(lines)
  raise TypeError(f"Unsupported value type: {type(val)}")


def file_type_for(path: str) -> str:
  ext = Path(path).suffix.lower()
  mapping = {
      ".cc": "sourcecode.cpp.cpp",
      ".cpp": "sourcecode.cpp.cpp",
      ".mm": "sourcecode.cpp.objcpp",
      ".m": "sourcecode.c.objc",
      ".c": "sourcecode.c.c",
      ".h": "sourcecode.c.h",
      ".hpp": "sourcecode.cpp.h",
      ".plist": "text.plist.xml",
      ".xcconfig": "text.xcconfig",
      ".xcframework": "wrapper.xcframework",
      ".framework": "wrapper.framework",
  }
  return mapping.get(ext, "text")


def generate(ios_dir: Path) -> None:
  spec_path = ios_dir / "tools/xcodeproj_spec.json"
  spec = json.loads(spec_path.read_text(encoding="utf-8"))

  project_name = spec["project_name"]
  obj_version = spec["object_version"]
  xcconfig_rel = spec["xcconfig"]
  info_plist_rel = spec["info_plist"]
  bridging_header_rel = spec.get("bridging_header")
  static_libs = spec["static_libraries"]
  app_spec = spec["app_target"]
  vendor_xcfws = spec.get("vendor_xcframeworks", [])

  sections: dict[str, list[str]] = {
      "PBXBuildFile": [],
      "PBXContainerItemProxy": [],
      "PBXFileReference": [],
      "PBXFileSystemSynchronizedRootGroup": [],
      "PBXFrameworksBuildPhase": [],
      "PBXGroup": [],
      "PBXNativeTarget": [],
      "PBXProject": [],
      "PBXResourcesBuildPhase": [],
      "PBXShellScriptBuildPhase": [],
      "PBXSourcesBuildPhase": [],
      "PBXTargetDependency": [],
      "XCBuildConfiguration": [],
      "XCConfigurationList": [],
  }

  used_ids: dict[str, str] = {}

  def reg(label: str) -> str:
    h = oid(label)
    if h in used_ids and used_ids[h] != label:
      raise RuntimeError(f"OID collision between {used_ids[h]!r} and {label!r}")
    used_ids[h] = label
    return h

  def add(sec: str, obj_id: str, comment: str | None, body: str) -> None:
    hdr = f"{obj_id} /* {comment} */" if comment else obj_id
    sections[sec].append(f"\t\t{hdr} = {body};")

  proj_id = reg(f"project:{project_name}")
  main_group_id = reg("group:main")
  products_group_id = reg("group:Products")
  config_group_id = reg("group:Config")
  native_group_id = reg("group:Native")
  vendor_group_id = reg("group:Vendor")
  frameworks_group_id = reg("group:Frameworks")
  bundle_res_group_id = reg("group:BundleResources")

  # Config file references (path relative to Config/).
  xcconfig_id = reg(f"fileref:{xcconfig_rel}")
  add(
      "PBXFileReference",
      xcconfig_id,
      Path(xcconfig_rel).name,
      f'{{isa = PBXFileReference; lastKnownFileType = text.xcconfig; path = {q(Path(xcconfig_rel).name)}; sourceTree = "<group>"; }}',
  )
  info_plist_id = reg(f"fileref:{info_plist_rel}")
  add(
      "PBXFileReference",
      info_plist_id,
      Path(info_plist_rel).name,
      f'{{isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = {q(Path(info_plist_rel).name)}; sourceTree = "<group>"; }}',
  )
  config_children = [(xcconfig_id, Path(xcconfig_rel).name), (info_plist_id, Path(info_plist_rel).name)]
  if bridging_header_rel:
    bh_id = reg(f"fileref:{bridging_header_rel}")
    add(
        "PBXFileReference",
        bh_id,
        Path(bridging_header_rel).name,
        f'{{isa = PBXFileReference; lastKnownFileType = sourcecode.c.h; path = {q(Path(bridging_header_rel).name)}; sourceTree = "<group>"; }}',
    )
    config_children.append((bh_id, Path(bridging_header_rel).name))

  # Synchronized root group.
  sync_dir = app_spec["synchronized_group"]
  sync_id = reg(f"syncgroup:{sync_dir}")
  add(
      "PBXFileSystemSynchronizedRootGroup",
      sync_id,
      sync_dir,
      f'{{\n\t\t\tisa = PBXFileSystemSynchronizedRootGroup;\n\t\t\tpath = {q(sync_dir)};\n\t\t\tsourceTree = "<group>";\n\t\t}}',
  )

  # Folder resources under BundleResources/.
  folder_res_refs: list[tuple[str, str]] = []
  for rel in app_spec.get("folder_resources", []):
    name = Path(rel).name
    fid = reg(f"fileref:{rel}")
    add(
        "PBXFileReference",
        fid,
        name,
        f'{{isa = PBXFileReference; lastKnownFileType = folder; path = {q(name)}; sourceTree = "<group>"; }}',
    )
    folder_res_refs.append((fid, name))

  # Vendor xcframeworks under Vendor/.
  xcfw_refs: dict[str, str] = {}
  for rel in vendor_xcfws:
    name = Path(rel).name
    fid = reg(f"fileref:{rel}")
    xcfw_refs[rel] = fid
    add(
        "PBXFileReference",
        fid,
        name,
        f'{{isa = PBXFileReference; lastKnownFileType = wrapper.xcframework; path = {q(name)}; sourceTree = "<group>"; }}',
    )

  # System frameworks (SDKROOT).
  all_sys_fws: set[str] = set(app_spec.get("system_frameworks", []))
  for lib in static_libs:
    all_sys_fws.update(lib.get("system_frameworks", []))
  sys_fw_refs: dict[str, str] = {}
  for fw in sorted(all_sys_fws):
    fid = reg(f"sysfw:{fw}")
    sys_fw_refs[fw] = fid
    fw_path = f"System/Library/Frameworks/{fw}.framework"
    add(
        "PBXFileReference",
        fid,
        f"{fw}.framework",
        f"{{isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = {q(fw + '.framework')}; path = {q(fw_path)}; sourceTree = SDKROOT; }}",
    )

  # Native source/header groups and file references.
  native_subdirs: dict[str, list[tuple[str, str]]] = {}
  native_filerefs: dict[str, str] = {}
  all_native_files: set[str] = set()
  for lib in static_libs:
    all_native_files.update(lib["sources"])
    all_native_files.update(lib.get("headers", []))
  for rel in sorted(all_native_files):
    parts = Path(rel).parts
    assert parts[0] == "Native" and len(parts) == 3, f"Unexpected native path: {rel}"
    subdir, fname = parts[1], parts[2]
    fid = reg(f"fileref:{rel}")
    native_filerefs[rel] = fid
    ftype = file_type_for(fname)
    add(
        "PBXFileReference",
        fid,
        fname,
        f'{{isa = PBXFileReference; lastKnownFileType = {ftype}; path = {q(fname)}; sourceTree = "<group>"; }}',
    )
    native_subdirs.setdefault(subdir, []).append((fid, fname))

  native_group_children = []
  for subdir in sorted(native_subdirs.keys()):
    sgid = reg(f"group:Native/{subdir}")
    children_lines = ",\n".join(
        f"\t\t\t\t{fid} /* {fname} */" for fid, fname in native_subdirs[subdir]
    )
    add(
        "PBXGroup",
        sgid,
        subdir,
        f'{{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n{children_lines},\n\t\t\t);\n\t\t\tpath = {q(subdir)};\n\t\t\tsourceTree = "<group>";\n\t\t}}',
    )
    native_group_children.append((sgid, subdir))

  # Target IDs and product references.
  target_ids: dict[str, str] = {}
  product_refs: dict[str, str] = {}
  for lib in static_libs:
    name = lib["name"]
    pname = lib["product_name"]
    target_ids[name] = reg(f"target:{name}")
    pid = reg(f"product:{pname}")
    product_refs[name] = pid
    add(
        "PBXFileReference",
        pid,
        pname,
        f"{{isa = PBXFileReference; explicitFileType = archive.ar; includeInIndex = 0; path = {q(pname)}; sourceTree = BUILT_PRODUCTS_DIR; }}",
    )

  app_name = app_spec["name"]
  app_product_name = f"{app_spec['product_name']}.app"
  target_ids[app_name] = reg(f"target:{app_name}")
  product_refs[app_name] = reg(f"product:{app_product_name}")
  add(
      "PBXFileReference",
      product_refs[app_name],
      app_product_name,
      f"{{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = {q(app_product_name)}; sourceTree = BUILT_PRODUCTS_DIR; }}",
  )

  def make_dep(owner: str, dep_name: str) -> str:
    proxy_id = reg(f"proxy:{owner}->{dep_name}")
    add(
        "PBXContainerItemProxy",
        proxy_id,
        "PBXContainerItemProxy",
        f"{{\n\t\t\tisa = PBXContainerItemProxy;\n\t\t\tcontainerPortal = {proj_id} /* Project object */;\n\t\t\tproxyType = 1;\n\t\t\tremoteGlobalIDString = {target_ids[dep_name]};\n\t\t\tremoteInfo = {q(dep_name)};\n\t\t}}",
    )
    dep_id = reg(f"dep:{owner}->{dep_name}")
    add(
        "PBXTargetDependency",
        dep_id,
        "PBXTargetDependency",
        f"{{\n\t\t\tisa = PBXTargetDependency;\n\t\t\ttarget = {target_ids[dep_name]} /* {dep_name} */;\n\t\t\ttargetProxy = {proxy_id} /* PBXContainerItemProxy */;\n\t\t}}",
    )
    return dep_id

  def make_config_list(
      owner_key: str,
      comment: str,
      debug_settings: dict,
      release_settings: dict,
      base_cfg: str | None = None,
  ) -> str:
    cfg_ids = []
    for cfg_name, settings in (("Debug", debug_settings), ("Release", release_settings)):
      cid = reg(f"cfg:{owner_key}:{cfg_name}")
      cfg_ids.append((cid, cfg_name))
      base_line = (
          f"\t\t\tbaseConfigurationReference = {base_cfg} /* {Path(xcconfig_rel).name} */;\n"
          if base_cfg
          else ""
      )
      bs = fmt_value(settings, 3)
      add(
          "XCBuildConfiguration",
          cid,
          cfg_name,
          f"{{\n\t\t\tisa = XCBuildConfiguration;\n{base_line}\t\t\tbuildSettings = {bs};\n\t\t\tname = {cfg_name};\n\t\t}}",
      )
    list_id = reg(f"cfglist:{owner_key}")
    clist = ",\n".join(f"\t\t\t\t{cid} /* {cname} */" for cid, cname in cfg_ids)
    add(
        "XCConfigurationList",
        list_id,
        comment,
        f"{{\n\t\t\tisa = XCConfigurationList;\n\t\t\tbuildConfigurations = (\n{clist},\n\t\t\t);\n\t\t\tdefaultConfigurationIsVisible = 0;\n\t\t\tdefaultConfigurationName = Release;\n\t\t}}",
    )
    return list_id

  # Static library targets.
  for lib in static_libs:
    name = lib["name"]
    tid = target_ids[name]

    src_bfs = []
    for rel in lib["sources"]:
      fname = Path(rel).name
      bf_id = reg(f"bf:{name}:src:{rel}")
      add(
          "PBXBuildFile",
          bf_id,
          f"{fname} in Sources",
          f"{{isa = PBXBuildFile; fileRef = {native_filerefs[rel]} /* {fname} */; }}",
      )
      src_bfs.append((bf_id, f"{fname} in Sources"))

    fw_bfs = []
    for fw in lib.get("system_frameworks", []):
      bf_id = reg(f"bf:{name}:fw:{fw}")
      add(
          "PBXBuildFile",
          bf_id,
          f"{fw}.framework in Frameworks",
          f"{{isa = PBXBuildFile; fileRef = {sys_fw_refs[fw]} /* {fw}.framework */; }}",
      )
      fw_bfs.append((bf_id, f"{fw}.framework in Frameworks"))
    for rel in lib.get("vendor_xcframeworks", []):
      fname = Path(rel).name
      bf_id = reg(f"bf:{name}:xcfw:{rel}")
      add(
          "PBXBuildFile",
          bf_id,
          f"{fname} in Frameworks",
          f"{{isa = PBXBuildFile; fileRef = {xcfw_refs[rel]} /* {fname} */; }}",
      )
      fw_bfs.append((bf_id, f"{fname} in Frameworks"))

    src_phase_id = reg(f"phase:{name}:Sources")
    src_lines = (
        ",\n".join(f"\t\t\t\t{i} /* {c} */" for i, c in src_bfs) + ",\n"
        if src_bfs
        else ""
    )
    add(
        "PBXSourcesBuildPhase",
        src_phase_id,
        "Sources",
        f"{{\n\t\t\tisa = PBXSourcesBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n{src_lines}\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t}}",
    )

    fw_phase_id = reg(f"phase:{name}:Frameworks")
    fw_lines = (
        ",\n".join(f"\t\t\t\t{i} /* {c} */" for i, c in fw_bfs) + ",\n"
        if fw_bfs
        else ""
    )
    add(
        "PBXFrameworksBuildPhase",
        fw_phase_id,
        "Frameworks",
        f"{{\n\t\t\tisa = PBXFrameworksBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n{fw_lines}\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t}}",
    )

    dep_ids = [make_dep(name, d) for d in lib.get("dependencies", [])]
    dep_lines = (
        ",\n".join(f"\t\t\t\t{d} /* PBXTargetDependency */" for d in dep_ids) + ",\n"
        if dep_ids
        else ""
    )
    bs = dict(lib["build_settings"])
    bs["PRODUCT_NAME"] = "$(TARGET_NAME)"
    cfg_list_id = make_config_list(
        name,
        f'Build configuration list for PBXNativeTarget "{name}"',
        bs,
        bs,
        base_cfg=xcconfig_id,
    )
    lib_phases = []
    lib_check = lib.get("check_script")
    if lib_check:
      sh_id = reg(f"phase:{name}:check")
      add(
          "PBXShellScriptBuildPhase",
          sh_id,
          lib_check["name"],
          f"{{\n\t\t\tisa = PBXShellScriptBuildPhase;\n\t\t\talwaysOutOfDate = 1;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n\t\t\t);\n\t\t\tinputFileListPaths = (\n\t\t\t);\n\t\t\tinputPaths = (\n\t\t\t);\n\t\t\tname = {q(lib_check['name'])};\n\t\t\toutputFileListPaths = (\n\t\t\t);\n\t\t\toutputPaths = (\n\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t\tshellPath = /bin/sh;\n\t\t\tshellScript = {q(lib_check['script'])};\n\t\t\tshowEnvVarsInLog = 0;\n\t\t}}",
      )
      lib_phases.append((sh_id, lib_check["name"]))
    lib_phases.append((src_phase_id, "Sources"))
    lib_phases.append((fw_phase_id, "Frameworks"))
    lib_phase_lines = ",\n".join(f"\t\t\t\t{i} /* {c} */" for i, c in lib_phases)
    add(
        "PBXNativeTarget",
        tid,
        name,
        f'{{\n\t\t\tisa = PBXNativeTarget;\n\t\t\tbuildConfigurationList = {cfg_list_id} /* Build configuration list for PBXNativeTarget "{name}" */;\n\t\t\tbuildPhases = (\n{lib_phase_lines},\n\t\t\t);\n\t\t\tbuildRules = (\n\t\t\t);\n\t\t\tdependencies = (\n{dep_lines}\t\t\t);\n\t\t\tname = {q(name)};\n\t\t\tproductName = {q(name)};\n\t\t\tproductReference = {product_refs[name]} /* {lib["product_name"]} */;\n\t\t\tproductType = "com.apple.product-type.library.static";\n\t\t}}',
    )

  # App target.
  app_tid = target_ids[app_name]
  app_phases = []

  check_spec = app_spec.get("check_script")
  if check_spec:
    sh_id = reg(f"phase:{app_name}:check")
    add(
        "PBXShellScriptBuildPhase",
        sh_id,
        check_spec["name"],
        f"{{\n\t\t\tisa = PBXShellScriptBuildPhase;\n\t\t\talwaysOutOfDate = 1;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n\t\t\t);\n\t\t\tinputFileListPaths = (\n\t\t\t);\n\t\t\tinputPaths = (\n\t\t\t);\n\t\t\tname = {q(check_spec['name'])};\n\t\t\toutputFileListPaths = (\n\t\t\t);\n\t\t\toutputPaths = (\n\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t\tshellPath = /bin/sh;\n\t\t\tshellScript = {q(check_spec['script'])};\n\t\t\tshowEnvVarsInLog = 0;\n\t\t}}",
    )
    app_phases.append((sh_id, check_spec["name"]))

  app_src_phase_id = reg(f"phase:{app_name}:Sources")
  add(
      "PBXSourcesBuildPhase",
      app_src_phase_id,
      "Sources",
      "{\n\t\t\tisa = PBXSourcesBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t}",
  )
  app_phases.append((app_src_phase_id, "Sources"))

  app_fw_bfs = []
  for dep_name in app_spec.get("dependencies", []):
    pname = Path([l["product_name"] for l in static_libs if l["name"] == dep_name][0]).name
    bf_id = reg(f"bf:{app_name}:lib:{dep_name}")
    add(
        "PBXBuildFile",
        bf_id,
        f"{pname} in Frameworks",
        f"{{isa = PBXBuildFile; fileRef = {product_refs[dep_name]} /* {pname} */; }}",
    )
    app_fw_bfs.append((bf_id, f"{pname} in Frameworks"))
  for rel in app_spec.get("vendor_xcframeworks", []):
    fname = Path(rel).name
    bf_id = reg(f"bf:{app_name}:xcfw:{rel}")
    add(
        "PBXBuildFile",
        bf_id,
        f"{fname} in Frameworks",
        f"{{isa = PBXBuildFile; fileRef = {xcfw_refs[rel]} /* {fname} */; }}",
    )
    app_fw_bfs.append((bf_id, f"{fname} in Frameworks"))
  for fw in app_spec.get("system_frameworks", []):
    bf_id = reg(f"bf:{app_name}:fw:{fw}")
    add(
        "PBXBuildFile",
        bf_id,
        f"{fw}.framework in Frameworks",
        f"{{isa = PBXBuildFile; fileRef = {sys_fw_refs[fw]} /* {fw}.framework */; }}",
    )
    app_fw_bfs.append((bf_id, f"{fw}.framework in Frameworks"))

  app_fw_phase_id = reg(f"phase:{app_name}:Frameworks")
  app_fw_lines = (
      ",\n".join(f"\t\t\t\t{i} /* {c} */" for i, c in app_fw_bfs) + ",\n"
      if app_fw_bfs
      else ""
  )
  add(
      "PBXFrameworksBuildPhase",
      app_fw_phase_id,
      "Frameworks",
      f"{{\n\t\t\tisa = PBXFrameworksBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n{app_fw_lines}\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t}}",
  )
  app_phases.append((app_fw_phase_id, "Frameworks"))

  app_res_bfs = []
  for fid, fname in folder_res_refs:
    bf_id = reg(f"bf:{app_name}:res:{fname}")
    add(
        "PBXBuildFile",
        bf_id,
        f"{fname} in Resources",
        f"{{isa = PBXBuildFile; fileRef = {fid} /* {fname} */; }}",
    )
    app_res_bfs.append((bf_id, f"{fname} in Resources"))
  app_res_phase_id = reg(f"phase:{app_name}:Resources")
  app_res_lines = (
      ",\n".join(f"\t\t\t\t{i} /* {c} */" for i, c in app_res_bfs) + ",\n"
      if app_res_bfs
      else ""
  )
  add(
      "PBXResourcesBuildPhase",
      app_res_phase_id,
      "Resources",
      f"{{\n\t\t\tisa = PBXResourcesBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n{app_res_lines}\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t}}",
  )
  app_phases.append((app_res_phase_id, "Resources"))

  app_dep_ids = [make_dep(app_name, d) for d in app_spec.get("dependencies", [])]
  app_dep_lines = (
      ",\n".join(f"\t\t\t\t{d} /* PBXTargetDependency */" for d in app_dep_ids) + ",\n"
      if app_dep_ids
      else ""
  )
  app_phase_lines = ",\n".join(f"\t\t\t\t{i} /* {c} */" for i, c in app_phases)
  app_bs = dict(app_spec["build_settings"])
  app_cfg_list_id = make_config_list(
      app_name,
      f'Build configuration list for PBXNativeTarget "{app_name}"',
      app_bs,
      app_bs,
      base_cfg=xcconfig_id,
  )
  add(
      "PBXNativeTarget",
      app_tid,
      app_name,
      f'{{\n\t\t\tisa = PBXNativeTarget;\n\t\t\tbuildConfigurationList = {app_cfg_list_id} /* Build configuration list for PBXNativeTarget "{app_name}" */;\n\t\t\tbuildPhases = (\n{app_phase_lines},\n\t\t\t);\n\t\t\tbuildRules = (\n\t\t\t);\n\t\t\tdependencies = (\n{app_dep_lines}\t\t\t);\n\t\t\tfileSystemSynchronizedGroups = (\n\t\t\t\t{sync_id} /* {sync_dir} */,\n\t\t\t);\n\t\t\tname = {q(app_name)};\n\t\t\tpackageProductDependencies = (\n\t\t\t);\n\t\t\tproductName = {q(app_name)};\n\t\t\tproductReference = {product_refs[app_name]} /* {app_product_name} */;\n\t\t\tproductType = "com.apple.product-type.application";\n\t\t}}',
  )

  # Top-level groups.
  main_children = [
      (sync_id, sync_dir),
      (bundle_res_group_id, "BundleResources"),
      (native_group_id, "Native"),
      (config_group_id, "Config"),
      (vendor_group_id, "Vendor"),
      (frameworks_group_id, "Frameworks"),
      (products_group_id, "Products"),
  ]
  add(
      "PBXGroup",
      main_group_id,
      None,
      "{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n"
      + ",\n".join(f"\t\t\t\t{i} /* {c} */" for i, c in main_children)
      + ',\n\t\t\t);\n\t\t\tsourceTree = "<group>";\n\t\t}',
  )
  add(
      "PBXGroup",
      config_group_id,
      "Config",
      "{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n"
      + ",\n".join(f"\t\t\t\t{cid} /* {cname} */" for cid, cname in config_children)
      + ',\n\t\t\t);\n\t\t\tpath = Config;\n\t\t\tsourceTree = "<group>";\n\t\t}',
  )
  add(
      "PBXGroup",
      bundle_res_group_id,
      "BundleResources",
      "{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n"
      + ",\n".join(f"\t\t\t\t{fid} /* {fname} */" for fid, fname in folder_res_refs)
      + ',\n\t\t\t);\n\t\t\tpath = BundleResources;\n\t\t\tsourceTree = "<group>";\n\t\t}',
  )
  add(
      "PBXGroup",
      native_group_id,
      "Native",
      "{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n"
      + ",\n".join(f"\t\t\t\t{sgid} /* {sub} */" for sgid, sub in native_group_children)
      + ',\n\t\t\t);\n\t\t\tpath = Native;\n\t\t\tsourceTree = "<group>";\n\t\t}',
  )
  add(
      "PBXGroup",
      vendor_group_id,
      "Vendor",
      "{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n"
      + ",\n".join(f"\t\t\t\t{xcfw_refs[rel]} /* {Path(rel).name} */" for rel in vendor_xcfws)
      + ',\n\t\t\t);\n\t\t\tpath = Vendor;\n\t\t\tsourceTree = "<group>";\n\t\t}',
  )
  add(
      "PBXGroup",
      frameworks_group_id,
      "Frameworks",
      "{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n"
      + ",\n".join(f"\t\t\t\t{sys_fw_refs[fw]} /* {fw}.framework */" for fw in sorted(all_sys_fws))
      + ',\n\t\t\t);\n\t\t\tname = Frameworks;\n\t\t\tsourceTree = "<group>";\n\t\t}',
  )
  all_product_labels = [(app_name, app_product_name)] + [
      (lib["name"], lib["product_name"]) for lib in static_libs
  ]
  all_products = [t for t, _ in all_product_labels]
  add(
      "PBXGroup",
      products_group_id,
      "Products",
      "{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n"
      + ",\n".join(f"\t\t\t\t{product_refs[t]} /* {pname} */" for t, pname in all_product_labels)
      + ',\n\t\t\t);\n\t\t\tname = Products;\n\t\t\tsourceTree = "<group>";\n\t\t}',
  )

  # Project build configurations & PBXProject.
  proj_debug = {
      "ALWAYS_SEARCH_USER_PATHS": "NO",
      "CLANG_ENABLE_MODULES": "YES",
      "CLANG_ENABLE_OBJC_ARC": "YES",
      "COPY_PHASE_STRIP": "NO",
      "DEBUG_INFORMATION_FORMAT": "dwarf",
      "ENABLE_STRICT_OBJC_MSGSEND": "YES",
      "ENABLE_TESTABILITY": "YES",
      "GCC_OPTIMIZATION_LEVEL": "0",
      "GCC_PREPROCESSOR_DEFINITIONS": ["DEBUG=1", "$(inherited)"],
      "ONLY_ACTIVE_ARCH": "YES",
      "SDKROOT": "iphoneos",
      "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG $(inherited)",
      "SWIFT_OPTIMIZATION_LEVEL": "-Onone",
  }
  proj_release = {
      "ALWAYS_SEARCH_USER_PATHS": "NO",
      "CLANG_ENABLE_MODULES": "YES",
      "CLANG_ENABLE_OBJC_ARC": "YES",
      "COPY_PHASE_STRIP": "NO",
      "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
      "ENABLE_NS_ASSERTIONS": "NO",
      "ENABLE_STRICT_OBJC_MSGSEND": "YES",
      "SDKROOT": "iphoneos",
      "SWIFT_COMPILATION_MODE": "wholemodule",
      "VALIDATE_PRODUCT": "YES",
  }
  proj_cfg_list = make_config_list(
      f"project:{project_name}",
      f'Build configuration list for PBXProject "{project_name}"',
      proj_debug,
      proj_release,
      base_cfg=xcconfig_id,
  )
  target_attrs = "\n".join(
      f"\t\t\t\t\t{target_ids[t]} = {{\n\t\t\t\t\t\tCreatedOnToolsVersion = 16.0;\n\t\t\t\t\t}};"
      for t in all_products
  )
  regions = ",\n".join(f"\t\t\t\t{q(r)}" for r in spec["known_regions"])
  targets_lines = ",\n".join(f"\t\t\t\t{target_ids[t]} /* {t} */" for t in all_products)
  add(
      "PBXProject",
      proj_id,
      "Project object",
      f"""{{
\t\t\tisa = PBXProject;
\t\t\tattributes = {{
\t\t\t\tBuildIndependentTargetsInParallel = 1;
\t\t\t\tLastSwiftUpdateCheck = 1600;
\t\t\t\tLastUpgradeCheck = 1600;
\t\t\t\tTargetAttributes = {{
{target_attrs}
\t\t\t\t}};
\t\t\t}};
\t\t\tbuildConfigurationList = {proj_cfg_list} /* Build configuration list for PBXProject "{project_name}" */;
\t\t\tdevelopmentRegion = {q(spec['development_region'])};
\t\t\thasScannedForEncodings = 0;
\t\t\tknownRegions = (
{regions},
\t\t\t);
\t\t\tmainGroup = {main_group_id};
\t\t\tminimizedProjectReferenceProxies = 1;
\t\t\tpreferredProjectObjectVersion = {obj_version};
\t\t\tproductRefGroup = {products_group_id} /* Products */;
\t\t\tprojectDirPath = "";
\t\t\tprojectRoot = "";
\t\t\ttargets = (
{targets_lines},
\t\t\t);
\t\t}}""",
  )

  # Assemble project.pbxproj.
  body_parts = [
      "// !$*UTF8*$!",
      "{",
      "\tarchiveVersion = 1;",
      "\tclasses = {",
      "\t};",
      f"\tobjectVersion = {obj_version};",
      "\tobjects = {",
  ]
  for sec in sorted(sections.keys()):
    entries = sections[sec]
    if not entries:
      continue
    body_parts.append(f"\n/* Begin {sec} section */")
    body_parts.extend(entries)
    body_parts.append(f"/* End {sec} section */")
  body_parts.extend([
      "\t};",
      f"\trootObject = {proj_id} /* Project object */;",
      "}",
      "",
  ])

  xcodeproj = ios_dir / f"{project_name}.xcodeproj"
  xcodeproj.mkdir(parents=True, exist_ok=True)
  (xcodeproj / "project.pbxproj").write_text("\n".join(body_parts), encoding="utf-8")

  ws_shared = xcodeproj / "project.xcworkspace/xcshareddata"
  ws_shared.mkdir(parents=True, exist_ok=True)
  (xcodeproj / "project.xcworkspace/contents.xcworkspacedata").write_text(
      """<?xml version="1.0" encoding="UTF-8"?>
<Workspace
   version = "1.0">
   <FileRef
      location = "self:">
   </FileRef>
</Workspace>
""",
      encoding="utf-8",
  )
  (ws_shared / "IDEWorkspaceChecks.plist").write_text(
      """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
\t<key>IDEDidComputeMac32BitWarning</key>
\t<true/>
</dict>
</plist>
""",
      encoding="utf-8",
  )

  schemes_dir = xcodeproj / "xcshareddata/xcschemes"
  schemes_dir.mkdir(parents=True, exist_ok=True)
  (schemes_dir / f"{app_name}.xcscheme").write_text(
      f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1600"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{app_tid}"
               BuildableName = "{app_product_name}"
               BlueprintName = "{app_name}"
               ReferencedContainer = "container:{project_name}.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES">
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{app_tid}"
            BuildableName = "{app_product_name}"
            BlueprintName = "{app_name}"
            ReferencedContainer = "container:{project_name}.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{app_tid}"
            BuildableName = "{app_product_name}"
            BlueprintName = "{app_name}"
            ReferencedContainer = "container:{project_name}.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
""",
      encoding="utf-8",
  )
  print(f"Generated {xcodeproj}")


if __name__ == "__main__":
  ios_root = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent
  generate(ios_root)
