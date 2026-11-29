## Role-based access control (RBAC) hierarchy, default token scopes, and per-role `dana.policy` privacy ceilings.
module Auth.Rbac
expose valid_role?,
normalize_role,
role_level,
role_at_least?,
default_scopes_for_role,
scope_subset_of_role?,
principal_has_scope?,
ceiling_for_role,
ceiling_min_group_size,
render_role_policy_text,
can_preview_asset?,
role_policy_json,
all_roles

use Arvo.ApiTokens
use Arvo.Dana.Policy
use Json
use Manifest.Config{Manifest, parse_manifest_text}

all_roles = ["viewer", "analyst", "operator", "admin"]

## Returns `true` iff `role` is one of `viewer`, `analyst`, `operator`, or `admin`.
fn valid_role?(role: Text) : Bool
  all_roles.contains?(role.trim.ascii_lowercase)
end

## Normalizes role text to lowercase valid role, defaulting unknown values to `"viewer"`.
fn normalize_role(role: Text) : Text
  clean = role.trim.ascii_lowercase
  if valid_role?(clean): clean else: "viewer"
end

## Numeric privilege rank (`viewer=1`, `analyst=2`, `operator=3`, `admin=4`).
fn role_level(role: Text) : Int
  clean = role.trim.ascii_lowercase
  if clean == "admin"
    4
  else if clean == "operator"
    3
  else if clean == "analyst"
    2
  else if clean == "viewer"
    1
  else
    0
  end
end

## Returns `true` iff `actual` is at least as privileged as `required`.
fn role_at_least?(actual: Text, required: Text) : Bool
  req_lvl = role_level(required)
  return false if req_lvl == 0
  role_level(actual) >= req_lvl
end

## Default scoped API permissions granted to each role when minting tokens without an override.
fn default_scopes_for_role(role: Text) : List(Text)
  clean = normalize_role(role)
  viewer_scopes = [
    "assets:read",
    "runs:read",
    "metrics:read",
    "contracts:read",
    "governance:read"
  ]
  analyst_scopes = viewer_scopes.concat([
    "assets:preview",
    "metrics:query",
    "dashboards:write",
    "copilot:use",
    "bridge:propose"
  ])
  operator_scopes = analyst_scopes.concat([
    "assets:write",
    "runs:write",
    "worlds:write",
    "sources:write",
    "schedules:write",
    "contracts:write",
    "exports:write",
    "bridge:review"
  ])
  if clean == "admin"
    ["*"]
  else if clean == "operator"
    operator_scopes
  else if clean == "analyst"
    analyst_scopes
  else
    viewer_scopes
  end
end

## Returns `true` iff every requested scope in `scopes` is permitted by `role`.
fn scope_subset_of_role?(role: Text, scopes: List(Text)) : Bool
  role_grants = default_scopes_for_role(role)
  for s in scopes
    clean = s.trim
    if not clean.empty?
      return false if not role_grants.any?(fn(g) ApiTokens.scope_matches?(g, clean) end)
    end
  end
  true
end

## Returns `true` iff `scopes` satisfies `required_scope` using `Arvo.ApiTokens.scope_matches?`.
fn principal_has_scope?(scopes: List(Text), required_scope: Text) : Bool
  req = required_scope.trim
  return true if req.empty?
  scopes.any?(fn(granted) ApiTokens.scope_matches?(granted, req) end)
end

fn base_ceiling_for_role(clean_role: Text) : Policy.RoleCeiling
  if clean_role == "admin"
    Policy.RoleCeiling(
      role: "admin",
      allow_tags: ["*"],
      allow_console_tags: ["*"],
      forbid_repl_sensitive?: false,
      forbid_manual_declassify?: false,
      forbid_local_http?: false,
      forbid_local_socket?: false,
      min_group_size: Some(1),
      allow_export_paths: ["**"],
      allow_https_hosts: [],
      allow_local_http_targets: [],
      allow_local_socket_paths: [],
      allow_write_targets: []
    )
  else if clean_role == "operator"
    Policy.RoleCeiling(
      role: "operator",
      allow_tags: ["public", "internal", "aggregate", "finance", "ops", "pii", "ferpa", "sensitive"],
      allow_console_tags: ["public", "internal", "aggregate", "finance", "ops"],
      forbid_repl_sensitive?: false,
      forbid_manual_declassify?: false,
      forbid_local_http?: false,
      forbid_local_socket?: false,
      min_group_size: Some(5),
      allow_export_paths: ["exports/**"],
      allow_https_hosts: [],
      allow_local_http_targets: [],
      allow_local_socket_paths: [],
      allow_write_targets: []
    )
  else if clean_role == "analyst"
    Policy.RoleCeiling(
      role: "analyst",
      allow_tags: ["public", "internal", "aggregate", "finance", "ops"],
      allow_console_tags: ["public", "internal", "aggregate", "finance", "ops"],
      forbid_repl_sensitive?: true,
      forbid_manual_declassify?: true,
      forbid_local_http?: false,
      forbid_local_socket?: true,
      min_group_size: Some(10),
      allow_export_paths: ["exports/**"],
      allow_https_hosts: [],
      allow_local_http_targets: [],
      allow_local_socket_paths: [],
      allow_write_targets: []
    )
  else
    pub = Policy.default_public_ceiling("viewer")
    Policy.RoleCeiling(
      role: "viewer",
      allow_tags: ["public"],
      allow_console_tags: ["public"],
      forbid_repl_sensitive?: pub.forbid_repl_sensitive?,
      forbid_manual_declassify?: pub.forbid_manual_declassify?,
      forbid_local_http?: true,
      forbid_local_socket?: true,
      min_group_size: Some(10),
      allow_export_paths: pub.allow_export_paths,
      allow_https_hosts: [],
      allow_local_http_targets: [],
      allow_local_socket_paths: [],
      allow_write_targets: []
    )
  end
end

## Resolves effective `Arvo.Dana.Policy.RoleCeiling` combining role defaults with `[rbac.role.<name>]` overrides.
fn ceiling_for_role(role: Text, m: Manifest) : Policy.RoleCeiling
  clean = normalize_role(role)
  base = base_ceiling_for_role(clean)
  case m.role_ceilings.get(clean)
    None: base
    Some(ov):
      eff_tags = if ov.allow_tags.empty?: base.allow_tags else: ov.allow_tags
      eff_console = if ov.allow_tags.empty?: base.allow_console_tags else: ov.allow_tags
      eff_k = case ov.min_group_size
        Some(n) if n > 0: Some(n)
        Some(_) | None: base.min_group_size
      end
      eff_exp = if ov.allow_export_paths.empty?: base.allow_export_paths else: ov.allow_export_paths
      Policy.RoleCeiling(
        role: base.role,
        allow_tags: eff_tags,
        allow_console_tags: eff_console,
        forbid_repl_sensitive?: base.forbid_repl_sensitive?,
        forbid_manual_declassify?: base.forbid_manual_declassify?,
        forbid_local_http?: base.forbid_local_http?,
        forbid_local_socket?: base.forbid_local_socket?,
        min_group_size: eff_k,
        allow_export_paths: eff_exp,
        allow_https_hosts: base.allow_https_hosts,
        allow_local_http_targets: base.allow_local_http_targets,
        allow_local_socket_paths: base.allow_local_socket_paths,
        allow_write_targets: base.allow_write_targets
      )
  end
end

## Returns integer `min_group_size` floor enforced for a ceiling (`0` if unset).
fn ceiling_min_group_size(c: Policy.RoleCeiling) : Int
  c.min_group_size or 0
end

## Renders the role's `dana.policy` (`version 1`) document via `Arvo.Dana.Policy.render_dana_policy`.
fn render_role_policy_text(role: Text, m: Manifest) : Text
  Policy.render_dana_policy(ceiling_for_role(role, m))
end

## Returns `true` iff every non-empty privacy tag on an asset falls inside `role`'s ceiling.
fn can_preview_asset?(role: Text, m: Manifest, asset_tags: List(Text)) : Bool
  c = ceiling_for_role(role, m)
  return true if c.allow_tags.contains?("*")
  for raw in asset_tags
    t = raw.trim.ascii_lowercase
    if not t.empty? and not c.allow_tags.contains?(t)
      return false
    end
  end
  true
end

## Serializes a role's effective ceiling and rendered `dana.policy` as JSON for Governance UI/API.
fn role_policy_json(role: Text, m: Manifest) : Json
  c = ceiling_for_role(role, m)
  Json.Object({
    "role": Json.String(c.role),
    "min_group_size": Json.int(ceiling_min_group_size(c)),
    "allow_tags": Json.Array(c.allow_tags.map(fn(t) Json.String(t) end)),
    "allow_console_tags": Json.Array(c.allow_console_tags.map(fn(t) Json.String(t) end)),
    "allow_export_paths": Json.Array(c.allow_export_paths.map(fn(p) Json.String(p) end)),
    "forbid_repl_sensitive": Json.Boolean(c.forbid_repl_sensitive?),
    "forbid_manual_declassify": Json.Boolean(c.forbid_manual_declassify?),
    "scopes": Json.Array(default_scopes_for_role(c.role).map(fn(s) Json.String(s) end)),
    "dana_policy": Json.String(Policy.render_dana_policy(c))
  })
end

test "Auth.Rbac enforces role hierarchy, scopes, PII preview ceilings, and manifest overrides"
  assert role_at_least?("admin", "operator")
  assert role_at_least?("operator", "analyst")
  assert role_at_least?("analyst", "viewer")
  assert not role_at_least?("analyst", "operator")
  assert not role_at_least?("viewer", "analyst")

  assert principal_has_scope?(default_scopes_for_role("analyst"), "metrics:query")
  assert not principal_has_scope?(default_scopes_for_role("analyst"), "runs:write")
  assert principal_has_scope?(default_scopes_for_role("admin"), "anything:arbitrary")
  assert scope_subset_of_role?("analyst", ["assets:read", "metrics:query"])
  assert not scope_subset_of_role?("analyst", ["runs:write"])

  m = case parse_manifest_text(
    """
    [project]
    name = "rbac-unit"

    [rbac.role.analyst]
    allow_tags = ["public", "aggregate"]
    min_group_size = 15
    allow_export_paths = ["exports/safe/**"]

    [asset.a]
    cmd = "echo ok"
    """,
    Env.of({})
  )
    Ok(v): v
    Error(_e): stop "manifest failed"
  end

  assert can_preview_asset?("analyst", m, ["public", "aggregate"])
  assert not can_preview_asset?("analyst", m, ["pii", "ferpa"])
  assert can_preview_asset?("operator", m, ["pii", "ferpa"])
  assert can_preview_asset?("admin", m, ["restricted_custom"])

  c_an = ceiling_for_role("analyst", m)
  assert ceiling_min_group_size(c_an) == 15
  pol = render_role_policy_text("analyst", m)
  assert pol.contains?("version 1")
  assert pol.contains?("min_group_size 15")
  assert pol.contains?("forbid repl_show_sensitive")
  assert pol.contains?("allow export \"exports/safe/**\"")
end
