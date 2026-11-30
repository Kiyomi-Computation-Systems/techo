# The health machine

Generated from the table in `src/techo/health-steps.sls`. Do not edit.
Regenerate with `scripts/guix-env make machines`; a test fails when this file differs.

`techo health`: one request to the running server's `/health`, on a libuv
loop of its own. It opens no database and takes no lock. It asks where the
server listens by the server's own reading, chez-http-server's
`address-from-environment`: `CHEZ_HTTP_HOST` (`0.0.0.0` is asked at
`127.0.0.1`, `::` at `::1`) and `CHEZ_HTTP_PORT`. A setting the server
refuses ends the run before the table, in the server's words, and so does
port 0: both exit 2.

The start arms a timer of 3 seconds and connects. The request is
`GET /health HTTP/1.1` with `Host` and `Connection: close`; the answer is read
once it is sent. The run ends at the first whole status line, through its
CRLF, and never waits for the end of the stream. Each piece of the answer is
added to what came before; at most the line's 256 bytes and its CRLF are
kept. The event is the verdict on the first line: `more` (no whole line
yet), `ok` (a 200), `other-status`, `garbled` (no HTTP/1.x status line) or
`too-long`. At the end the shell closes the timer and the connection, so a
success never waits for the timer, and drops whatever reports in after.

```mermaid
stateDiagram-v2
    connecting --> sending: connected
    connecting --> ended: connect-failed, bad-address, timer
    sending --> reading: sent
    sending --> ended: send-failed, timer
    reading --> reading: more
    reading --> ended: ok, other-status, garbled, too-long, end-of-stream, read-failed, timer
```

## The rows

Any other pair cannot happen: the step raises.

| State | Event | Next | Command |
|---|---|---|---|
| connecting | connected | sending | send |
| connecting | connect-failed | ended | end |
| connecting | bad-address | ended | end |
| connecting | timer | ended | end |
| sending | sent | reading | read |
| sending | send-failed | ended | end |
| sending | timer | ended | end |
| reading | more | reading | wait |
| reading | ok | ended | end |
| reading | other-status | ended | end |
| reading | garbled | ended | end |
| reading | too-long | ended | end |
| reading | end-of-stream | ended | end |
| reading | read-failed | ended | end |
| reading | timer | ended | end |

## What each ending says

`A` is the address asked, `HOST:PORT`, an IPv6 host in brackets. `WHY` is
libuv's text for the error, `N` the status. Exit 0 prints on standard
output; any other on standard error.

| Ending | Exit | Line |
|---|---|---|
| a setting the server refuses | 2 | `health: ` and the server's reason |
| port 0 | 2 | `health: CHEZ_HTTP_PORT is 0, so health cannot know the server's port` |
| ok | 0 | `ok` |
| connect-failed | 1 | `health: cannot connect to A: WHY` |
| bad-address | 2 | `health: CHEZ_HTTP_HOST is not an IPv4 or IPv6 literal` |
| send-failed | 1 | `health: cannot send the request to A: WHY` |
| other-status | 1 | `health: A answered N, not 200` |
| garbled | 1 | `health: A answered with no HTTP/1.x status line` |
| too-long | 1 | `health: A answered a status line over 256 bytes` |
| end-of-stream | 1 | `health: A closed the connection before a status line` |
| read-failed | 1 | `health: cannot read the answer from A: WHY` |
| timer | 1 | `health: no answer in 3 seconds` |
