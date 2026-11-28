## Pure-Mo TOML v1.0 subset parser & JSON object extractors for `danaflow.toml`.
module Manifest.Toml
expose TomlError(..),
parse,
obj_table,
obj_str,
obj_int,
obj_bool,
obj_str_list,
obj_table_list,
obj_str_map

use Json

struct TomlError
  line: Int
  col: Int
  message: Text
end

struct Cursor
  chars: List(Char)
  len: Int
  pos: Int
  line: Int
  col: Int
end

fn make_cursor(src: Text) : Cursor
  cs = src.chars
  Cursor(chars: cs, len: cs.size, pos: 0, line: 1, col: 1)
end

fn peek(c: Cursor) : Option(Char)
  c.chars.get(c.pos)
end

fn peek_at(c: Cursor, offset: Int) : Option(Char)
  c.chars.get(c.pos + offset)
end

fn advance(c: Cursor) : Cursor
  case c.chars.get(c.pos)
    None: c
    Some(ch):
      if ch == '\n'
        Cursor(chars: c.chars, len: c.len, pos: c.pos + 1, line: c.line + 1, col: 1)
      else
        Cursor(chars: c.chars, len: c.len, pos: c.pos + 1, line: c.line, col: c.col + 1)
      end
  end
end

fn advance_n(c: Cursor, n: Int) : Cursor
  var cur = c
  var k = 0
  while k < n
    cur = advance(cur)
    k += 1
  end
  cur
end

fn err_at(c: Cursor, msg: Text) : TomlError
  TomlError(line: c.line, col: c.col, message: msg)
end

fn skip_hspace(c: Cursor) : Cursor
  var cur = c
  while true
    case peek(cur)
      Some(ch) if ch == ' ' or ch == '\t': cur = advance(cur)
      Some(_) | None: break
    end
  end
  cur
end

fn skip_to_eol(c: Cursor) : Cursor
  var cur = c
  while true
    case peek(cur)
      None: break
      Some(ch):
        break if ch == '\n'
        cur = advance(cur)
    end
  end
  cur
end

fn skip_ws_and_comments(c: Cursor) : Cursor
  var cur = c
  while true
    case peek(cur)
      Some(ch) if ch == ' ' or ch == '\t' or ch == '\n' or ch == '\r':
        cur = advance(cur)
      Some(ch) if ch == '#':
        cur = skip_to_eol(cur)
      Some(_) | None:
        break
    end
  end
  cur
end

fn is_bare_key_char(ch: Char) : Bool
  ch.ascii_letter? or ch.ascii_digit? or ch == '_' or ch == '-'
end

fn match_triple?(c: Cursor, q: Char) : Bool
  peek(c) == Some(q) and peek_at(c, 1) == Some(q) and peek_at(c, 2) == Some(q)
end

fn unescape_char(ch: Char) : Char
  if ch == 'n'
    '\n'
  else if ch == 't'
    '\t'
  else if ch == 'r'
    '\r'
  else
    ch
  end
end

fn parse_multiline_basic(c0: Cursor) : Result((Text, Cursor), TomlError)
  var cur = advance_n(c0, 3)
  if peek(cur) == Some('\r') and peek_at(cur, 1) == Some('\n')
    cur = advance_n(cur, 2)
  else if peek(cur) == Some('\n')
    cur = advance(cur)
  end
  var out = []
  var done = false
  while not done
    case peek(cur)
      None: return Error(err_at(c0, "unterminated multiline string literal"))
      Some(ch):
        if ch == '"' and match_triple?(cur, '"')
          cur = advance_n(cur, 3)
          done = true
        else if ch == '\\'
          cur = advance(cur)
          case peek(cur)
            None: return Error(err_at(cur, "unterminated string escape"))
            Some(esc):
              if esc == '\n' or esc == '\r'
                cur = skip_ws_and_comments(cur)
              else
                out = out.append(unescape_char(esc))
                cur = advance(cur)
              end
          end
        else
          out = out.append(ch)
          cur = advance(cur)
        end
    end
  end
  Ok((Text.from_chars(out), cur))
end

fn parse_basic_string(c0: Cursor) : Result((Text, Cursor), TomlError)
  if match_triple?(c0, '"')
    return parse_multiline_basic(c0)
  end
  var cur = advance(c0)
  var out = []
  var done = false
  while not done
    case peek(cur)
      None: return Error(err_at(c0, "unterminated string literal"))
      Some(ch):
        if ch == '\n'
          return Error(err_at(c0, "unterminated string literal"))
        else if ch == '"'
          cur = advance(cur)
          done = true
        else if ch == '\\'
          cur = advance(cur)
          case peek(cur)
            None: return Error(err_at(cur, "unterminated string escape"))
            Some(esc):
              out = out.append(unescape_char(esc))
              cur = advance(cur)
          end
        else
          out = out.append(ch)
          cur = advance(cur)
        end
    end
  end
  Ok((Text.from_chars(out), cur))
end

fn parse_literal_string(c0: Cursor) : Result((Text, Cursor), TomlError)
  if match_triple?(c0, '\'')
    var cur = advance_n(c0, 3)
    if peek(cur) == Some('\n')
      cur = advance(cur)
    end
    var out = []
    var done = false
    while not done
      case peek(cur)
        None: return Error(err_at(c0, "unterminated multiline literal string"))
        Some(ch):
          if ch == '\'' and match_triple?(cur, '\'')
            cur = advance_n(cur, 3)
            done = true
          else
            out = out.append(ch)
            cur = advance(cur)
          end
      end
    end
    return Ok((Text.from_chars(out), cur))
  end

  var cur = advance(c0)
  var out = []
  var done = false
  while not done
    case peek(cur)
      None: return Error(err_at(c0, "unterminated literal string"))
      Some(ch):
        if ch == '\n'
          return Error(err_at(c0, "unterminated literal string"))
        else if ch == '\''
          cur = advance(cur)
          done = true
        else
          out = out.append(ch)
          cur = advance(cur)
        end
    end
  end
  Ok((Text.from_chars(out), cur))
end

fn parse_key_part(c0: Cursor) : Result((Text, Cursor), TomlError)
  cur = skip_hspace(c0)
  case peek(cur)
    None: Error(err_at(cur, "expected TOML key"))
    Some(ch):
      if ch == '"'
        parse_basic_string(cur)
      else if ch == '\''
        parse_literal_string(cur)
      else if is_bare_key_char(ch)
        var p = cur
        var out = []
        while true
          case peek(p)
            Some(kch) if is_bare_key_char(kch):
              out = out.append(kch)
              p = advance(p)
            Some(_) | None: break
          end
        end
        Ok((Text.from_chars(out), p))
      else
        Error(err_at(cur, "expected TOML key"))
      end
  end
end

fn parse_key_path(c0: Cursor) : Result((List(Text), Cursor), TomlError)
  (k0, c1) = try parse_key_part(c0)
  var keys = [k0]
  var cur = skip_hspace(c1)
  while peek(cur) == Some('.')
    cur = skip_hspace(advance(cur))
    (kn, c_next) = try parse_key_part(cur)
    keys = keys.append(kn)
    cur = skip_hspace(c_next)
  end
  Ok((keys, cur))
end

fn is_scalar_stop(ch: Char) : Bool
  ch == ' ' or ch == '\t' or ch == '\n' or ch == '\r' or ch == '#' or ch == ',' or ch == ']' or ch == '}'
end

fn parse_scalar(c0: Cursor) : Result((Json, Cursor), TomlError)
  var cur = c0
  var out = []
  while true
    case peek(cur)
      None: break
      Some(ch):
        break if is_scalar_stop(ch)
        out = out.append(ch)
        cur = advance(cur)
    end
  end
  raw = Text.from_chars(out)
  return Error(err_at(c0, "expected TOML value")) if raw.empty?
  return Ok((Json.Boolean(true), cur)) if raw == "true"
  return Ok((Json.Boolean(false), cur)) if raw == "false"

  clean_num = raw.replace("_", "")
  if clean_num.contains?(".") or clean_num.contains?("e") or clean_num.contains?("E")
    case clean_num.to_float
      Some(f):
        jf = try Json.float(f).or_fail(err_at(c0, "non-finite float '#{raw}'"))
        Ok((jf, cur))
      None: Error(err_at(c0, "invalid TOML value '#{raw}'"))
    end
  else
    case clean_num.to_int
      Some(n): Ok((Json.int(n), cur))
      None: Error(err_at(c0, "invalid TOML value '#{raw}'"))
    end
  end
end

fn set_map_path(
  m: Map(Text, Json),
  path: List(Text),
  val: Json,
  append_last_array?: Bool
) : Result(Map(Text, Json), Text)
  return Error("empty path") if path.empty?
  head = path.first or ""
  tail = path.drop(1)
  if tail.empty?
    if append_last_array?
      cur_arr = case m.get(head)
        Some(Json.Array(xs)): xs
        None: []
        Some(other):
          case other
            Json.Array(_): []
            Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Object(_):
              return Error("key '#{head}' already exists as non-array table")
          end
      end
      return Ok(m.set(head, Json.Array(cur_arr.append(val))))
    else
      return Ok(m.set(head, val))
    end
  end

  case m.get(head) or Json.Null
    Json.Null:
      sub = try set_map_path({}, tail, val, append_last_array?)
      Ok(m.set(head, Json.Object(sub)))
    Json.Object(sub_m):
      sub = try set_map_path(sub_m, tail, val, append_last_array?)
      Ok(m.set(head, Json.Object(sub)))
    Json.Array(arr):
      return Error("cannot traverse empty array table '#{head}'") if arr.empty?
      last_item = arr.last or Json.Null
      case last_item
        Json.Object(sub_m):
          next_sub = try set_map_path(sub_m, tail, val, append_last_array?)
          next_arr = arr.take(arr.size - 1).append(Json.Object(next_sub))
          Ok(m.set(head, Json.Array(next_arr)))
        Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_):
          Error("array table item '#{head}' is not an object")
      end
    Json.Boolean(_) | Json.Number(_) | Json.String(_):
      Error("key '#{head}' is not a table")
  end
end

fn ensure_table_path(m: Map(Text, Json), path: List(Text)) : Result(Map(Text, Json), Text)
  return Ok(m) if path.empty?
  head = path.first or ""
  tail = path.drop(1)
  case m.get(head) or Json.Null
    Json.Null:
      sub = try ensure_table_path({}, tail)
      Ok(m.set(head, Json.Object(sub)))
    Json.Object(sub_m):
      sub = try ensure_table_path(sub_m, tail)
      Ok(m.set(head, Json.Object(sub)))
    Json.Array(arr):
      return Ok(m) if tail.empty?
      return Error("empty array table '#{head}'") if arr.empty?
      last_item = arr.last or Json.Null
      case last_item
        Json.Object(sub_m):
          next_sub = try ensure_table_path(sub_m, tail)
          Ok(m.set(head, Json.Array(arr.take(arr.size - 1).append(Json.Object(next_sub)))))
        Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_):
          Error("array element for '#{head}' is not a table")
      end
    Json.Boolean(_) | Json.Number(_) | Json.String(_):
      Error("key '#{head}' conflicts with existing scalar value")
  end
end

fn parse_value(c0: Cursor, depth: Int) : Result((Json, Cursor), TomlError)
  return Error(err_at(c0, "TOML nesting limit exceeded")) if depth > 32
  cur = skip_hspace(c0)
  case peek(cur)
    None: Error(err_at(cur, "expected TOML value"))
    Some(ch):
      if ch == '"'
        (s, c1) = try parse_basic_string(cur)
        Ok((Json.String(s), c1))
      else if ch == '\''
        (s, c1) = try parse_literal_string(cur)
        Ok((Json.String(s), c1))
      else if ch == '['
        var p = skip_ws_and_comments(advance(cur))
        var items = []
        while peek(p) != Some(']')
          return Error(err_at(p, "unterminated TOML array")) if peek(p) is None
          (item, p1) = try parse_value(p, depth + 1)
          items = items.append(item)
          p = skip_ws_and_comments(p1)
          if peek(p) == Some(',')
            p = skip_ws_and_comments(advance(p))
          else if peek(p) != Some(']')
            return Error(err_at(p, "expected ',' or ']' in TOML array"))
          end
        end
        Ok((Json.Array(items), advance(p)))
      else if ch == '{'
        var p = skip_ws_and_comments(advance(cur))
        var m = {}
        while peek(p) != Some('}')
          return Error(err_at(p, "unterminated inline TOML table")) if peek(p) is None
          (kpath, p1) = try parse_key_path(p)
          p2 = skip_ws_and_comments(p1)
          return Error(err_at(p2, "expected '=' in inline table")) if peek(p2) != Some('=')
          p3 = skip_ws_and_comments(advance(p2))
          (val, p4) = try parse_value(p3, depth + 1)
          snap_p = p
          m = case set_map_path(m, kpath, val, false)
            Ok(nm): nm
            Error(msg): return Error(err_at(snap_p, msg))
          end
          p = skip_ws_and_comments(p4)
          if peek(p) == Some(',')
            p = skip_ws_and_comments(advance(p))
          else if peek(p) != Some('}')
            return Error(err_at(p, "expected ',' or '}' in inline table"))
          end
        end
        Ok((Json.Object(m), advance(p)))
      else
        parse_scalar(cur)
      end
  end
end

fn finish_line(c: Cursor) : Result(Cursor, TomlError)
  p = skip_hspace(c)
  case peek(p)
    None: Ok(p)
    Some(ch):
      if ch == '\n'
        Ok(advance(p))
      else if ch == '\r'
        p1 = advance(p)
        Ok(if peek(p1) == Some('\n'): advance(p1) else: p1)
      else if ch == '#'
        p1 = skip_to_eol(p)
        Ok(if peek(p1) == Some('\n'): advance(p1) else: p1)
      else
        Error(err_at(p, "unexpected trailing characters after TOML statement"))
      end
  end
end

## Parses a TOML document string into its root `Map(Text, Json)` table.
fn parse(src: Text) : Result(Map(Text, Json), TomlError)
  var cur = skip_ws_and_comments(make_cursor(src))
  var root = {}
  var section = []

  while peek(cur) is Some(_)
    snap = cur
    if peek(cur) == Some('[')
      is_array = peek_at(cur, 1) == Some('[')
      p = advance_n(cur, if is_array: 2 else: 1)
      (spath, p1) = try parse_key_path(p)
      p2 = skip_hspace(p1)
      if is_array
        return Error(err_at(p2, "expected ']]' closing array table header")) if not (
          peek(p2) == Some(']') and peek_at(p2, 1) == Some(']')
        )
        p3 = try finish_line(advance_n(p2, 2))
        root = case set_map_path(root, spath, Json.Object({}), true)
          Ok(nr): nr
          Error(msg): return Error(err_at(snap, msg))
        end
        section = spath
        cur = skip_ws_and_comments(p3)
      else
        return Error(err_at(p2, "expected ']' closing table header")) if peek(p2) != Some(']')
        p3 = try finish_line(advance(p2))
        root = case ensure_table_path(root, spath)
          Ok(nr): nr
          Error(msg): return Error(err_at(snap, msg))
        end
        section = spath
        cur = skip_ws_and_comments(p3)
      end
    else
      (kpath, p1) = try parse_key_path(cur)
      p2 = skip_hspace(p1)
      return Error(err_at(p2, "expected '=' after key")) if peek(p2) != Some('=')
      p3 = skip_hspace(advance(p2))
      (val, p4) = try parse_value(p3, 0)
      p5 = try finish_line(p4)
      full_path = section.concat(kpath)
      root = case set_map_path(root, full_path, val, false)
        Ok(nr): nr
        Error(msg): return Error(err_at(snap, msg))
      end
      cur = skip_ws_and_comments(p5)
    end
  end
  Ok(root)
end

## Extracts a table map from a `Json.Object`.
fn obj_table(m: Map(Text, Json), key: Text) : Map(Text, Json)
  case m.get(key) or Json.Null
    Json.Object(sub): sub
    Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): {}
  end
end

## Extracts a trimmed optional text field from a table map.
fn obj_str(m: Map(Text, Json), key: Text) : Option(Text)
  case m.get(key) or Json.Null
    Json.String(s): Some(s)
    Json.Null | Json.Boolean(_) | Json.Number(_) | Json.Array(_) | Json.Object(_): None
  end
end

## Extracts an integer field from a table map.
fn obj_int(m: Map(Text, Json), key: Text) : Option(Int)
  case m.get(key)
    Some(v): v.int_at("")
    None: None
  end
end

## Extracts a boolean field from a table map.
fn obj_bool(m: Map(Text, Json), key: Text) : Option(Bool)
  case m.get(key) or Json.Null
    Json.Boolean(b): Some(b)
    Json.Null | Json.Number(_) | Json.String(_) | Json.Array(_) | Json.Object(_): None
  end
end

## Extracts a list of strings from a table map.
fn obj_str_list(m: Map(Text, Json), key: Text) : List(Text)
  case m.get(key) or Json.Null
    Json.Array(items):
      items.filter_map(
        fn(item)
          case item
            Json.String(s): Some(s)
            Json.Null | Json.Boolean(_) | Json.Number(_) | Json.Array(_) | Json.Object(_): None
          end
        end
      )
    Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Object(_): []
  end
end

## Extracts a list of table maps (e.g. `checks = [{ ... }]` or `[[checks]]`).
fn obj_table_list(m: Map(Text, Json), key: Text) : List(Map(Text, Json))
  case m.get(key) or Json.Null
    Json.Array(items):
      items.filter_map(
        fn(item)
          case item
            Json.Object(sub): Some(sub)
            Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): None
          end
        end
      )
    Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Object(_): []
  end
end

## Extracts a `Map(Text, Text)` from an inline or sectioned TOML table.
fn obj_str_map(m: Map(Text, Json), key: Text) : Map(Text, Text)
  var out = {}
  for (k, v) in obj_table(m, key).entries
    case v
      Json.String(s): out = out.set(k, s)
      Json.Boolean(b): out = out.set(k, if b: "true" else: "false")
      Json.Number(_):
        case v.int_at("")
          Some(n): out = out.set(k, "#{n}")
          None: Unit
        end
      Json.Null | Json.Array(_) | Json.Object(_): Unit
    end
  end
  out
end

test "parses full danaflow.toml features: sections, dotted keys, inline tables, arrays, and array tables"
  sample = """
    # DanaFlow manifest
    [project]
    name = "wts-lake"
    max_parallel = 4

    [env.local]
    wrapper = ["fnox", "exec", "--"]
    db = { WtsLake = "postgresql://localhost/wts", Analytics = "sqlite://local.db" }

    [asset.retention_cohorts]
    group = "features"
    dana = "dana/retention_cohorts.dana"
    deps = [
      "raw_students",
      "raw_enrollments", # trailing comment
    ]
    min_rows = 100
    checks = [
      { name = "dana_tests", kind = "dana_test", blocking = true },
      { name = "odcs", cmd = "datakeel check contracts/retention.yaml", blocking = false },
    ]
    """
  doc = case parse(sample)
    Ok(d): d
    Error(_): stop "parse"
  end
  proj = obj_table(doc, "project")
  assert obj_str(proj, "name") == Some("wts-lake")
  assert obj_int(proj, "max_parallel") == Some(4)

  envs = obj_table(doc, "env")
  loc = obj_table(envs, "local")
  assert obj_str_list(loc, "wrapper") == ["fnox", "exec", "--"]
  assert obj_str_map(loc, "db").get("WtsLake") == Some("postgresql://localhost/wts")

  assets = obj_table(doc, "asset")
  ret = obj_table(assets, "retention_cohorts")
  assert obj_str(ret, "group") == Some("features")
  assert obj_str_list(ret, "deps") == ["raw_students", "raw_enrollments"]
  checks = obj_table_list(ret, "checks")
  assert checks.size == 2
  assert obj_bool(checks.get(0) or {}, "blocking") == Some(true)
  assert obj_bool(checks.get(1) or {}, "blocking") == Some(false)
end
