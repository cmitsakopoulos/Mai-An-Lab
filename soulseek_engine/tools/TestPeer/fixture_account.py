"""Give a disposable loopback Soulfind account one day of privileges."""

import hashlib
import secrets
import sqlite3


def seed_one_day(database, username, password):
    salt = secrets.token_hex(16)
    iterations = 100_000
    digest = hashlib.pbkdf2_hmac("sha512", password.encode(), salt.encode(), iterations)
    encoded = f"$pbkdf2-sha512$i={iterations}${salt}${digest.hex()}"
    with sqlite3.connect(database) as db:
        db.execute(
            "INSERT INTO users(username,password,privileges) VALUES (?,?,unixepoch()+86400)",
            (username, encoded),
        )
