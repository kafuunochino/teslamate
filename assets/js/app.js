import "../css/app.scss";

import "phoenix_html";
import { Socket } from "phoenix";
import { LiveSocket } from "phoenix_live_view";

import * as hooks from "./hooks";
import { mountPasswordControls } from "./passwords.mjs";
import { mountCaptcha } from "./captcha.mjs";

import { keepReadingPosition } from "./reading-position.mjs";

keepReadingPosition(window, document);
mountCaptcha(window, document);
mountPasswordControls(window, document);

import { mountPortal, mountInvitationCopy } from "./portal.mjs";
mountPortal(window, document);
mountInvitationCopy(window, document);

const csrfToken = document
  .querySelector("meta[name='csrf-token']")
  .getAttribute("content");

const liveSocket = new LiveSocket(
  document.documentElement.dataset.livePath || "/live",
  Socket,
  {
    hooks,
    // Only the record ID is needed to remount an open inline editor.
    // LiveView recovers its fields separately after the server checks access.
    params: (root) => ({
      editing_charge:
        root?.querySelector?.("#charge-cost-form")?.dataset.charge,
      _csrf_token: csrfToken,
      baseUrl: window.location.origin,
      referrer: document.referrer,
      tz: Intl && Intl.DateTimeFormat().resolvedOptions().timeZone,
    }),
  },
);

liveSocket.connect();

// liveSocket.enableDebug();
// liveSocket.enableLatencySim(1000);
// window.liveSocket = liveSocket;

import "./main";
