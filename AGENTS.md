# cursor-session-sync

Windows command that signs the Cursor CLI in from the desktop login.

- D, with `tgc` selected by `versions "Tgc_default"`. Version and boundary checks are `@nogc`.
- `policy.sdl` stores a boundary only when a CLI build changes the assumption. Later builds keep the earlier rule.
- Do not print `CURSOR_API_KEY`, session tokens, or ciphertext. Metadata only: lengths, prefix class, email, versions, exit codes.
- Do not use the CLI to list, resume, or read chats.
- `third_party/prohelp` is a local checkout of `openshellorg/prohelp`. It is not committed. CI checks that repo out into the same path.
- Exit 0: signed in. Exit 1: local or network error, leave `policy.sdl` alone. Exit 10: stop. Commit `policy.sdl` if the command changed it. Do not invent a new recovery.
