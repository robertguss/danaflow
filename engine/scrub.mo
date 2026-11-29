## Secret value & token pattern scrubber preventing credentials from reaching MoDB logs or SSE streams.
module Engine.Scrub
expose redact_secrets,
redact_lines,
collect_env_secrets,
mask_url_passwords

default_secret_env_vars = [
  "DATABASE_URL",
  "SLACK_WEBHOOK_URL",
  "ALERT_WEBHOOK_URL",
  "DANAFLOW_API_TOKEN",
  "DANAFLOW_ADMIN_PASSWORD",
  "ARVO_SECRET_KEY",
  "POPULI_API_TOKEN",
  "CANVAS_DAP_CLIENT_SECRET",
  "CANVAS_TOKEN",
  "AWS_SECRET_ACCESS_KEY",
  "AWS_SESSION_TOKEN",
  "R2_SECRET_ACCESS_KEY",
  "S3_SECRET_KEY",
  "DANAFLOW_S3_SECRET_ACCESS_KEY",
  "GITHUB_TOKEN",
  "DANAFLOW_OIDC_CLIENT_SECRET",
  "DANABOOK_API_TOKEN",
  "DANABOOK_AUTH_TOKEN"
]

token_prefixes = ["gho_", "ghp_", "github_pat_", "sk-", "xoxb-", "xoxp-", "xoxa-", "df_live_", "df_agent_"]

fn is_tok_char(c: Char) : Bool
  c.ascii_letter? or c.ascii_digit? or c == '_' or c == '-' or c == '.'
end

fn join_chars(cs: List(Char)) : Text
  Text.from_chars(cs)
end

fn mask_prefix_tokens(input: Text, prefix: Text) : Text
  return input if not input.contains?(prefix)
  chars = input.chars
  pchars = prefix.chars
  plen = pchars.size
  total = chars.size
  var out = []
  var i = 0
  while i < total
    var matched = i + plen <= total
    if matched
      var j = 0
      while j < plen and matched
        if (chars.get(i + j) or ' ') != (pchars.get(j) or ' ')
          matched = false
        end
        j += 1
      end
    end
    if matched and i + plen < total and is_tok_char(chars.get(i + plen) or ' ')
      var end_i = i + plen
      while end_i < total and is_tok_char(chars.get(end_i) or ' ')
        end_i += 1
      end
      for rc in "[REDACTED:secret]".chars
        out = out.append(rc)
      end
      i = end_i
    else
      out = out.append(chars.get(i) or ' ')
      i += 1
    end
  end
  join_chars(out)
end

fn mask_bearer_tokens(input: Text) : Text
  return input if not input.contains?("Bearer ")
  parts = input.split("Bearer ")
  var out = []
  for (idx, part) in parts.enumerate
    if idx == 0
      out = out.append(part)
    else
      pcs = part.chars
      var j = 0
      while j < pcs.size
        ch = pcs.get(j) or ' '
        break if ch == ' ' or ch == '\t' or ch == '\n' or ch == '\r' or ch == '"' or ch == '\'' or ch == ','
        j += 1
      end
      if j > 0
        rest = join_chars(pcs.drop(j))
        out = out.append("[REDACTED:secret]#{rest}")
      else
        out = out.append(part)
      end
    end
  end
  out.join("Bearer ")
end

## Masks `scheme://user:PASSWORD@host` passwords while keeping scheme, username, host, and db visible.
fn mask_url_passwords(input: Text) : Text
  return input if not (input.contains?("://") and input.contains?("@"))
  parts = input.split("://")
  var out = []
  for (idx, part) in parts.enumerate
    if idx == 0
      out = out.append(part)
    else
      # Scan authority up to first '/', ' ', '"', '\'', or '\n'
      pcs = part.chars
      var auth_end = 0
      var at_pos = -1
      var colon_pos = -1
      while auth_end < pcs.size
        c = pcs.get(auth_end) or ' '
        break if c == '/' or c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == '"' or c == '\''
        if c == '@'
          at_pos = auth_end
          break
        end
        if c == ':' and colon_pos == -1
          colon_pos = auth_end
        end
        auth_end += 1
      end
      if at_pos > 0 and colon_pos >= 0 and colon_pos < at_pos
        head = join_chars(pcs.take(colon_pos + 1))
        tail = join_chars(pcs.drop(at_pos))
        out = out.append("#{head}[REDACTED:secret]#{tail}")
      else
        out = out.append(part)
      end
    end
  end
  out.join("://")
end

## Extracts secret substrings (env var values and URL credentials) from `env` without exposing them.
fn collect_env_secrets(env: Env, extra_var_names: List(Text)) : List(Text)
  names = default_secret_env_vars.concat(extra_var_names).unique
  var secrets = []
  for name in names
    trimmed_name = name.trim
    if not trimmed_name.empty?
      case env.get(trimmed_name)
        Some(v):
          val = v.trim
          if not val.empty?
            if val.contains?("://") and val.contains?("@")
              # Extract credential password after first ':' before '@'
              after_scheme = (val.split("://").get(1) or "")
              user_pass = after_scheme.split("@").get(0) or ""
              if user_pass.contains?(":")
                pw = user_pass.split(":").get(1) or ""
                if pw.byte_count >= 4
                  secrets = secrets.append(pw)
                end
              else if val.byte_count >= 4
                secrets = secrets.append(val)
              end
            else if val.byte_count >= 4
              secrets = secrets.append(val)
            end
          end
        None: Unit
      end
    end
  end
  secrets.sort_by_desc(fn(s) s.byte_count end).unique
end

## Redacts explicit secret values (len >= 4), token prefixes, Bearer headers, and URL passwords.
fn redact_secrets(text: Text, secrets: List(Text)) : Text
  examples
    redact_secrets("Connecting to postgresql://admin:supersecret@db.internal:5432/wts", []) ==
      "Connecting to postgresql://admin:[REDACTED:secret]@db.internal:5432/wts"
    redact_secrets("Authorization: Bearer tok_live_987654", []) ==
      "Authorization: Bearer [REDACTED:secret]"
    redact_secrets("token=ghp_abc123XYZ", []) == "token=[REDACTED:secret]"
    redact_secrets("loaded key mySecretVal99 successfully", ["mySecretVal99"]) ==
      "loaded key [REDACTED:secret] successfully"
  end

  var cur = text
  for sec in secrets.sort_by_desc(fn(s) s.byte_count end)
    if sec.byte_count >= 4 and cur.contains?(sec)
      cur = cur.replace(sec, "[REDACTED:secret]")
    end
  end
  cur = mask_url_passwords(cur)
  cur = mask_bearer_tokens(cur)
  for pfx in token_prefixes
    cur = mask_prefix_tokens(cur, pfx)
  end
  cur
end

## Redacts every line in `lines` using `redact_secrets`.
fn redact_lines(lines: List(Text), secrets: List(Text)) : List(Text)
  lines.map(fn(line) redact_secrets(line, secrets) end)
end

test "redact_secrets scrubs URLs, Bearer headers, GitHub/API tokens, and env secret values"
  env = Env.of({
    "DATABASE_URL": "postgresql://wts_ro:s3cr3tPass!@pg.internal:5432/wts",
    "POPULI_API_TOKEN": "pop_9911223344",
    "DANAFLOW_OIDC_CLIENT_SECRET": "oidcSecret999",
    "DANABOOK_AUTH_TOKEN": "dbkAuthTok888",
    "CUSTOM_KEY": "customSecretVal"
  })
  secs = collect_env_secrets(env, ["CUSTOM_KEY"])
  raw = "Using s3cr3tPass! token=pop_9911223344 oidc=oidcSecret999 dbk=dbkAuthTok888 k=customSecretVal gh=gho_xyz123987 df=df_live_tok1234567890_abc agent=df_agent_tok9988_xyz Bearer secretHeader1"
  scrubbed = redact_secrets(raw, secs)
  assert not scrubbed.contains?("s3cr3tPass!")
  assert not scrubbed.contains?("pop_9911223344")
  assert not scrubbed.contains?("oidcSecret999")
  assert not scrubbed.contains?("dbkAuthTok888")
  assert not scrubbed.contains?("customSecretVal")
  assert not scrubbed.contains?("gho_xyz123987")
  assert not scrubbed.contains?("df_live_tok1234567890_abc")
  assert not scrubbed.contains?("df_agent_tok9988_xyz")
  assert not scrubbed.contains?("secretHeader1")
  assert scrubbed.contains?("[REDACTED:secret]")
end
