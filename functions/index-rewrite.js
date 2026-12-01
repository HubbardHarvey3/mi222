// Viewer-request function for 222commission.org.
// 1. Redirect the bare domain to www (the canonical host the old site used).
// 2. S3 behind OAC doesn't serve directory indexes, so map "/path/" to
//    "/path/index.html". Paths without a trailing slash are not redirected.
var CANONICAL = "www.222commission.org";

function handler(event) {
  var request = event.request;
  var host = request.headers.host && request.headers.host.value;

  if (host && host !== CANONICAL && host.indexOf("cloudfront.net") === -1) {
    return {
      statusCode: 301,
      statusDescription: "Moved Permanently",
      headers: { location: { value: "https://" + CANONICAL + request.uri } },
    };
  }

  if (request.uri.endsWith("/")) {
    request.uri += "index.html";
  }
  return request;
}
