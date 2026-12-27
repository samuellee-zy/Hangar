// Anonymous fixture only. No text, user identifiers, input values, page links,
// cookies or page contents are exposed to the runner.
(() => {
  const visible = (selector) => Array.from(document.querySelectorAll(selector))
    .some((node) => node.getClientRects().length > 0)
  if (!document.body) return 'waiting'
  if (visible('#challenge-stage, #challenge-form, #cf-challenge-running, [data-testid="captcha"]') ||
      /just a moment|verif(y|ying) you are human|security check/i.test(document.title)) return 'verification'
  if (visible('input[autocomplete="username"], input[type="password"], #identifierId')) return 'sign-in-form'
  if (location.hostname === 'accounts.google.com' && visible('button#synthetic-workspace-case:enabled'))
    return 'workspace-test'
  if (location.hostname === 'x.com') {
    if (visible('article#synthetic-video-case button[data-hangar-video]:enabled')) return 'x-video-test'
    if (visible('[data-testid="loginButton"], a[href="/login"], a[href="/i/flow/login"]')) return 'sign-in-link'
    if (visible('[data-testid="error-detail"], [data-testid="errorPage"]') ||
        /something went wrong|try again later/i.test(document.body.innerText.slice(0, 360))) return 'site-error'
    if (/unsupported browser|browser is no longer supported/i.test(document.body.innerText.slice(0, 360)))
      return 'unsupported-browser'
  }
  if (visible('a[href*="/login"], a[href*="/sign-in"], a[href*="/signin"], button[name="login"]'))
    return 'sign-in-link'
  if (visible('canvas, svg, video, main, form, [role="main"], iframe, h1, h2, button, a, img')) return 'content'
  return document.body.innerText.trim() ? 'text' : 'empty'
})()
