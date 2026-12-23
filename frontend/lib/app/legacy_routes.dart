/// M14-B1: the app moved from Today · Farm · Work · Money · Settings to Today · Store · Money · More (· Animals).
/// Every old path keeps working: links in alerts and push notifications, bookmarks, screens reopened from the outbox
/// and older servers' `fix_path` values are sent to their new home here (query kept).
///
/// Ordered: the first prefix that matches whole path segments wins.
const legacyPrefixes = <(String, String)>[
  ('/settings/people', '/money'), // dead link of old servers: workers are a Money tab
  ('/settings/stock/request', '/more/buying/request'),
  ('/settings/stock/rfq-form', '/more/buying/rfq-form'),
  ('/settings/stock/rfq', '/more/buying/rfq'),
  ('/settings/stock/trip-form', '/more/buying/trip-form'),
  ('/settings/stock/trip', '/more/buying/trip'),
  ('/settings/stock', '/store'),
  ('/stock', '/store'), // dead link of old servers
  ('/settings/harvest', '/more/sales'),
  ('/settings/assets', '/more/machines'),
  ('/settings/gate', '/more/visitors'),
  ('/settings', '/more'), // files, notifications, alerts, records, insights, ask, team, approvals
  ('/farm/field', '/more/farm'), // old servers linked a field edit screen that never existed
  ('/farm', '/more/farm'),
  ('/work', '/more/work'),
  ('/money/books', '/more/books'), // M15: Books left Money for its own More row
];

/// The new location for an old [uri], or null when it is already current.
String? legacyRedirect(Uri uri) {
  final path = uri.path;
  for (final (from, to) in legacyPrefixes) {
    if (path != from && !path.startsWith('$from/')) continue;
    var rest = path.substring(from.length);
    if (from == '/farm/field') rest = '';
    // Old servers linked `/farm/plot/<id>/edit`: the plot screen is where its area is edited.
    if (rest.endsWith('/edit')) rest = rest.substring(0, rest.length - 5);
    return uri.replace(path: '$to$rest').toString();
  }
  return null;
}
