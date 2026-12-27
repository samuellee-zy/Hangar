import Foundation

func isCalendarStartReminder(scheme: String?, host: String?, port: Int?, message: String) -> Bool {
  guard scheme?.lowercased() == "https", host?.lowercased() == "calendar.google.com",
    port == nil || port == 443
  else { return false }

  // Calendar can append a location or conferencing details after the start time.
  let time = #"(?:\d{1,2}:[0-5]\d(?:\s*[ap]\.?m\.?)?|\d{1,2}\s*[ap]\.?m\.?)"#
  let start = #"\bis starting at\s+\#(time)(?=\s|[,;]|\.?\s*\z)"#
  return message.range(of: start, options: [.regularExpression, .caseInsensitive]) != nil
}
