## Slack Block Kit & generic JSON webhook failure/anomaly notifier with secret scrubbing.
module Engine.Alerts
expose dispatch_failure_alert

use Engine.Scrub
use Http
use Json
use Store.ControlPlane
use Store.Schema{AlertReceipt}

## Sends a Slack Block Kit or generic JSON webhook alert for a failed/anomalous run and logs receipt.
fn dispatch_failure_alert(
  files: Files,
  db_path: Text,
  net: Network,
  clock: Clock,
  webhook_opt: Option(Text),
  project_name: Text,
  run_id: Text,
  asset_key: Text,
  severity: Text,
  raw_summary: Text,
  secrets: List(Text)
) : Option(AlertReceipt)
  url = case webhook_opt
    Some(u) if not u.trim.empty?: u.trim
    Some(_) | None: return None
  end
  clean_summary = Scrub.redact_secrets(raw_summary, secrets)
  payload = if url.contains?("hooks.slack.com")
    Json.Object({
      "text": Json.String("[DanaFlow:#{project_name}] #{severity} on `#{asset_key}` (#{run_id}): #{clean_summary}"),
      "blocks": Json.Array([
        Json.Object({
          "type": Json.String("section"),
          "text": Json.Object({
            "type": Json.String("mrkdwn"),
            "text": Json.String("*DanaFlow #{severity}* — `#{project_name}`\n*Asset:* `#{asset_key}`\n*Run:* `#{run_id}`\n#{clean_summary}")
          })
        })
      ])
    })
  else
    Json.Object({
      "event": Json.String("danaflow.alert"),
      "project": Json.String(project_name),
      "run_id": Json.String(run_id),
      "asset_key": Json.String(asset_key),
      "severity": Json.String(severity),
      "summary": Json.String(clean_summary),
      "timestamp": Json.String(clock.now.to_text)
    })
  end

  (status_code, ok, note) = case Http.post(url).json(payload).within(8.seconds).send(net)
    Ok(resp): (resp.status, resp.ok?, clean_summary)
    Error(e): (0, false, "webhook delivery error: #{e}")
  end

  case ControlPlane.record_alert(
    files,
    db_path,
    clock,
    run_id,
    asset_key,
    severity,
    Scrub.mask_url_passwords(url),
    status_code,
    ok,
    note
  )
    Ok(rec): Some(rec)
    Error(_): None
  end
end
