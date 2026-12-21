type severity = Error | Warning | Note | Help

type t = {
  severity : severity;
  code : string;
  message : string;
  span : Span.t;
}

let error ?(code = "E0000") ?(span = Span.dummy) message =
  { severity = Error; code; message; span }

let show d =
  let sev =
    match d.severity with
    | Error -> "error"
    | Warning -> "warning"
    | Note -> "note"
    | Help -> "help"
  in
  Printf.sprintf "%s[%s]: %s (%s)" sev d.code d.message (Span.show d.span)
