# backup-status

Bash-Skript für ein Desktop-Widget (z. B. Cinnamon-Desklet "commandResult"), das den
Zustand von **Timeshift** und **BackInTime** anzeigt. Die Ausgabe ist Pango-Markup.

## Anzeige

- Status: Backup läuft / Bereinigung läuft / bereit
- Letzter und nächster Lauf je Timeshift und BackInTime-Profil (aus Cron und systemd-Timern)
- Nächstes Backup als Countdown, farbig nach Dringlichkeit
- Voraussichtliche Dauer (Median der letzten Snapshots)
- **Nächste Bereinigung** mit der Zahl der Snapshots, die der nächste Lauf voraussichtlich löscht

## Erkennung laufender Aktionen

- Timeshift: `rsync` auf den Snapshot-Ordner = Backup, `rm` = Bereinigung. Kurze Pausen
  dazwischen zeigen "Timeshift aktiv".
- BackInTime: `backup-job` im Hauptprozess = Backup. Hilfsprozesse (`rsync`, `rm`, `find`)
  im Snapshot-Ordner des Profils: Ziel `new_snapshot` = Backup, sonst Bereinigung.

## Anpassen

Im Konfigurationsblock am Anfang des Skripts (die Werte im Repository sind Beispiele):

- `TS_DIR`, `TS_CONF`: Timeshift-Snapshots und `timeshift.json`
- `BIT_NAME`, `BIT_ID`, `BIT_DIR`, `BIT_LABEL`: BackInTime-Profile und Snapshot-Ordner
  (`<Ziel>/backintime/<Host>/<User>/<Profil-ID>`)
- `BIT_KEEP_*`, `BIT_MAX_AGE_DAYS`: Aufbewahrungsregeln aus der BackInTime-Konfiguration
  (`sudo grep smart_remove /root/.config/backintime/config`)

## Voraussetzungen

bash, python3, `sudo` ohne Passwort für `crontab -l` und `cat` der Timeshift-Konfiguration
(sonst zeigt das Skript "kein sudo-Zugriff" bzw. nur den nächsten Termin).

## Hinweis

Die Zahl bei "löschen" ist eine Schätzung. Bei Timeshift gilt ein gleitendes Fenster
(ein Snapshot je Tag, wenn der letzte mindestens eine Periode alt ist), bei BackInTime
eine Simulation von `smart_remove`. Abweichungen an Tages- und Wochengrenzen sind möglich.
