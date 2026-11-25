# cso-moot

Web launcher for CSO-Moot-Kit, the diagnostic and repair toolkit used by Computer Service Owatonna technicians.

On an **online** Windows 10/11 PC, in **PowerShell run as administrator**:

```powershell
irm https://raw.githubusercontent.com/mstanton/cso-moot/main/launch.ps1 | iex
```

`launch.ps1` downloads the release zip named in it, checks the SHA-256 pinned in it, and only then extracts it to `%ProgramData%\CSO-Moot-Kit\` and runs it. When the kit exits, the report and a log bundle are on the Desktop, and the kit's code is removed.

This repository only distributes the launcher and the release zips (on the Releases page). The toolkit's source is maintained separately.
