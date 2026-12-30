#!/usr/bin/env python3
"""The two ACME requests of replace-certificates.sh (#1103), with python3-acme (RFC 8555 7.3.6 and
7.6).

    acme-requests.py <directory URL> <CA file or ""> revoke <certificate.pem> <its key.pem>
    acme-requests.py <directory URL> <CA file or ""> deactivate <account URL> <account key.pem>

Prints what is true afterwards: `revoked`, `already revoked`, `deactivated` or `already
deactivated`. Ends with 1 and the server's words otherwise. Never prints a key.
"""

import base64
import json
import os
import sys
from pathlib import Path

import josepy
from acme import client, messages
from cryptography import x509
from cryptography.hazmat.primitives.serialization import Encoding


class Body(dict):
    """A request body as `ClientNetwork` takes one."""

    def json_dumps(self, **_):
        return json.dumps(self)


def main(argv):
    if len(argv) != 5 or argv[2] not in ("revoke", "deactivate"):
        sys.exit(__doc__)
    directory_url, ca, action, first, key_file = argv
    if ca:
        os.environ["REQUESTS_CA_BUNDLE"] = ca
    # cert-manager makes RSA keys unless told otherwise.
    net = client.ClientNetwork(josepy.JWKRSA.load(Path(key_file).read_bytes()), user_agent="replace-certificates")
    directory = net.get(directory_url).json()
    try:
        if action == "revoke":
            certificate = x509.load_pem_x509_certificate(Path(first).read_bytes()).public_bytes(Encoding.DER)
            # Signed with the certificate's own key: no account is needed. Reason 1: keyCompromise.
            body = Body(certificate=base64.urlsafe_b64encode(certificate).rstrip(b"=").decode(), reason=1)
            net.post(directory["revokeCert"], body, new_nonce_url=directory["newNonce"])
            print("revoked")
        else:
            net.account = messages.RegistrationResource(uri=first, body=messages.Registration())
            answer = net.post(first, Body(status="deactivated"), new_nonce_url=directory["newNonce"]).json()
            if answer.get("status") != "deactivated":
                sys.exit(f"the account is still '{answer.get('status')}'")
            print("deactivated")
    except messages.Error as error:
        if error.typ.endswith(":alreadyRevoked"):
            print("already revoked")
        elif error.typ.endswith(":unauthorized") and action == "deactivate" and "deactivated" in (error.detail or ""):
            print("already deactivated")
        else:
            sys.exit(f"the server refused: {error.typ} {error.detail}")


if __name__ == "__main__":
    main(sys.argv[1:])
