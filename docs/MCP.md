# RW Pass for local MCP clients

MCP is off by default. Direct macOS builds, Linux and Windows package a
`rw-pass-mcp` helper next to the main executable. This feature is unavailable
in the sandboxed Mac App Store and TestFlight builds and on mobile.

## Connect an agent

1. Open a disposable vault for the first test. Right-click a folder in the
   sidebar, choose **Share with MCP…** and confirm. To share just one entry,
   right-click it, choose **Edit entry**, select **On** under **MCP access**
   and click **Save entry**.
2. In **Settings → MCP**, enable the local server. Use **Copy command** to get the absolute
   executable path for the copy of RW Pass you are running.
3. In the agent's MCP settings, add a local stdio server named `rw-pass`.
   Use the copied path as the executable, without arguments or a shell.
   Restart the client if needed. No master password, database path or token
   belongs in the client configuration.
4. Ask the agent to search for a test entry. Check the client name, connection
   number, vault and entry count in RW Pass. Choose **Allow for this session**
   only for a request you just initiated. **Deny** is the default focus.

For Codex on macOS, install the direct download in Applications and launch
it from there before registering the helper. Other installations should
substitute the actual copied path.

```sh
codex mcp add rw-pass -- "/Applications/RW Pass.app/Contents/MacOS/rw-pass-mcp"
codex mcp get rw-pass
```

For clients that accept JSON configuration, merge this server with the
existing settings. Escape backslashes in Windows paths.

```json
{
  "mcpServers": {
    "rw-pass": {
      "command": "/absolute/path/to/rw-pass-mcp",
      "args": []
    }
  }
}
```

## What approval means

A grant covers one live helper connection to one unlocked vault. Different
connections require separate consent even if they use the same name. The
session follows the MCP process, which some clients reuse across conversations.
The client supplies its own name. Another application running as the same
OS user can also request access. Reject unexpected prompts.

The first tool call asks for permission. Discovery works without an unlocked
vault. **Revoke** in **Settings → MCP**, disabling the server, disconnecting,
locking, opening a vault again or replacing it from SFTP ends the grant.
A fresh request can prompt again. Unanswered prompts expire after 60 seconds.
MCP cannot unlock the vault. Keep normal automatic locking enabled.

**Approved agents can receive plaintext passwords, notes and current 2FA
codes.** A client may log results, retain them in history or send them to
a remote provider. Providing both factors to one agent reduces their
separation. Share the minimum needed, use dedicated accounts and inspect
notes and URLs for extra secrets before sharing. Revocation cannot retract
data already delivered. An in-progress write may finish after a disconnect.

## Sharing rules

- The most specific rule wins. An entry uses its own rule first, then the
  nearest folder rule up to the vault root. Without a grant it stays private.
  The recycle bin and templates are always blocked.
- Right-click a folder at any level to share it or choose **Exclude from
  MCP**. Both rules apply to existing and future children that inherit them.
  **Use parent MCP rule** clears an override. At the root, use **Reset MCP
  rule** to return to private by default. An explicitly shared subfolder or
  entry stays shared even if you exclude its parent.
- In **Edit entry**, choose **Folder** to inherit, **On** to share explicitly,
  **Type only** on direct macOS builds to allow typing and metadata searches,
  or **Off** to keep it private. **Save entry** writes the change together
  with other edits. **Cancel** discards it.
- A hub icon beside the folder count or in the **MCP** column means shared,
  including inherited access. A keyboard marks **Type only** entries. A dash
  means private. Hover for details or click the header to sort. Right-click
  the header to show or hide the column.
- Rules travel with the encrypted KDBX. The enable switch and connection grants
  are local. Review permissions after importing or synchronizing a vault.
- All authorized clients of this vault see the same shared set. Changes take
  effect on the next call. Moving an item changes what it inherits.
- Agent-created entries have an explicit grant. The default destination is a
  dedicated **MCP** inbox identified by encrypted metadata. An existing folder
  with the same name is left alone. Other entries placed in the inbox by hand
  follow normal rules. Agents can alternatively select a shared folder.
  Excluding the inbox prevents default creation there.

## Auto-Type on direct macOS builds

1. Enable **Settings → MCP → Enable Auto-Type**. It starts off. Use **Check
   access** and grant Accessibility to the copy of RW Pass you intend to run.
   Changing the switch ends prior approvals.
2. Open **Edit entry** and set its URL to the HTTPS login page. Check the
   hostname and port, including any dedicated authentication subdomain.
   Choose **Type only** to keep the entry searchable while blocking
   `get_entry` and `get_totp`. This is an explicit entry rule. **On** also
   allows those two tools. The keyboard icon means **Type only**.
3. Choose an **Auto-Type pattern**. The default uses the nearest KDBX folder
   sequence or `{USERNAME}{TAB}{PASSWORD}`. Save the entry. This uses the
   standard KDBX Auto-Type settings, so edits can affect other KeePass clients.
4. Search for the entry first to approve the session. Put the matching
   page in the foreground and focus the first empty field. If Auto-Type
   itself opened the approval dialog, no keys were sent. Restore focus first.

An example call to `auto_type` uses `{"id":"<entry UUID>"}`. The optional
`pattern` selects `entry` (saved sequence), `login` (username, Tab, password),
`username`, `password` or `totp`. Use `totp` on a separate second-factor
screen at the same origin. The agent cannot provide text, a target URL,
arbitrary keystrokes or a custom sequence. The user can build a custom
sequence in the editor with each of `{USERNAME}`, `{PASSWORD}` and `{TOTP}`
at most once and one to three `{TAB}` tokens between fields. For example,
`{USERNAME}{TAB}{TAB}{PASSWORD}` can skip a checkbox.

A disabled entry or folder Auto-Type setting blocks typing. The saved pattern
ignores a final `{ENTER}` on imported sequences. Other unsupported tokens
cause the saved sequence to fail. Window associations are preserved and
ignored. RW Pass does not press Enter or use the clipboard. A page may
submit itself when filled. The response `{"sent":true}` only confirms that
events were posted. Check the form before continuing. On failure check for
partial input before deciding whether to repeat the operation.

The direct Mac app checks the foreground process signature, window,
accessible web area, exact HTTPS origin and focused control. It requires a
secure text field for passwords. It stops on unexpected focus changes.
Safari, Chrome, Firefox, Edge, Brave and the Codex desktop app are eligible
when their signed builds expose these properties. Background tabs, apps
without a verifiable web origin and virtual focus alone are unsupported.
The macOS App Store build excludes the keyboard driver.

**Type only limits what MCP returns.** The site receives the typed input.
A client with browser control may still inspect fields, capture keystrokes or
use the signed-in session. Focus can change between checking and posting an
event. Use trusted agents and sites. Avoid switching windows while typing.

## Tools

| Tool | Input and output |
| --- | --- |
| `search_entries` | Optional `query` matches title, username or URL. Returns shared IDs, titles, usernames, URLs and TOTP availability. Restricted entries include `auto_type_only: true`. |
| `list_folders` | Returns names and IDs of shared destinations. |
| `get_entry` | Entry `id`. Returns the visible fields plus password and notes. |
| `get_totp` | Entry `id`. Returns the current code and validity information. |
| `auto_type` | Direct macOS only. Entry `id` and optional `pattern`. Sends keys to the focused HTTPS form and returns status only. |
| `create_entry` | Required `title`. Optional `username`, `password`, `url`, `notes` and `group_id`. Returns a new ID after local encrypted save. |

Both lists take an optional nonnegative `offset` and return up to 50 items.
Use `next_offset` until it is null. A lost write acknowledgement is ambiguous.
Check the vault before retrying. No tool edits, deletes, changes permissions,
exports attachments, reads history or retrieves the OTP configuration. RW Pass
also masks fields containing an otpauth URI or a recognizable copy of that
entry's configured Base32 seed. Arbitrary secrets in free text remain sensitive.

## Local transport

The [MCP stdio transport](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports)
carries newline-delimited JSON-RPC. The helper connects to the desktop process
over a Unix socket in the user's private runtime directory on macOS and Linux.
Windows uses loopback with two random connection tokens in a per-user ACL
protected descriptor. There is no HTTP endpoint. Only one instance can own
the local endpoint. The desktop app validates the connection and the Rust
core checks the vault session, tool arguments and current permissions on each
call. The helper has no vault key or independent KDBX access.
