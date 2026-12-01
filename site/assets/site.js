// Mobile nav toggle + prayer-letter signup form.
(function () {
  var toggle = document.querySelector(".nav-toggle");
  var nav = document.getElementById("site-nav");
  if (toggle && nav) {
    toggle.addEventListener("click", function () {
      var open = nav.classList.toggle("open");
      toggle.setAttribute("aria-expanded", open ? "true" : "false");
    });
  }

  // One message for every failure except bad input: server busy, daily cap,
  // rate limit, network down, or anything unexpected.
  var TRY_LATER = "Sorry, we couldn't sign you up right now. Please try again in 5 minutes.";

  // Show an error banner when a no-JavaScript submission bounced back.
  var err = /[?&]error=([a-z0-9]+)/.exec(location.search);
  if (err) {
    var s = document.querySelector(".signup .form-status");
    if (s) {
      s.textContent = err[1] === "1"
        ? "Sorry, that didn't go through. Please check your details and try again."
        : TRY_LATER;
      s.className = "form-status err";
    }
  }

  document.querySelectorAll("form[data-signup]").forEach(function (form) {
    var status = form.parentNode.querySelector(".form-status");
    var button = form.querySelector("button[type=submit]");
    var label = button.textContent;

    form.addEventListener("submit", function (e) {
      e.preventDefault();
      if (!form.reportValidity()) return;

      var data = {};
      new FormData(form).forEach(function (v, k) { data[k] = v; });

      button.disabled = true;
      button.textContent = "Sending…";
      status.textContent = "";
      status.className = "form-status";

      fetch(form.action, {
        method: "POST",
        headers: { "Content-Type": "application/json", Accept: "application/json" },
        body: JSON.stringify(data),
      })
        .then(function (r) {
          return r.json().catch(function () { return {}; }).then(function (j) {
            return { ok: r.ok && j && j.ok === true, status: r.status, j: j || {} };
          });
        })
        .then(function (res) {
          if (res.ok) {
            form.parentNode.classList.add("done");
            status.textContent = "Thank you, " + data.first + "! You're on the list for future prayer letters.";
            status.className = "form-status ok";
          } else if (res.status === 400 && res.j.error) {
            // Bad input: the server says what to fix.
            status.textContent = res.j.error;
            status.className = "form-status err";
          } else {
            status.textContent = TRY_LATER;
            status.className = "form-status err";
          }
        })
        .catch(function () {
          // Network failure, timeout, or anything unexpected.
          status.textContent = TRY_LATER;
          status.className = "form-status err";
        })
        .finally(function () {
          button.disabled = false;
          button.textContent = label;
        });
    });
  });
})();
