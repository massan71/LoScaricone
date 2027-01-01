# Lo Scaricone

App macOS nativa per scaricare file e cartelle dai link pubblici MEGA. Richiede macOS 14 o successivo, senza dipendenze esterne.

- Scelta dei file nelle cartelle, coda, pausa e ripresa anche dopo il riavvio
- Se MEGA impone un'attesa per il limite di traffico, riprende da solo quando è finita
- Icona nella barra dei menu con avanzamento, velocità e comandi principali
- Fascia oraria: scarica solo nelle ore scelte, per esempio di notte
- Coda riordinabile trascinando i file: chi è in cima ha la precedenza
- Limite di velocità per tutti i download insieme, modificabile al volo
- Pulsante per tenere sveglio il Mac finché la coda non è finita
- Notifica quando la coda finisce e avviso quando esce una nuova versione
- Decifratura locale e verifica di integrità di ogni file
- Link presi da Safari: pulsante "Da Safari", menu Servizi o trascinamento
- Traffico della sola app attraverso un proxy SOCKS5 autenticato, con server NordVPN preimpostati: si accende e si cambia server dalla finestra principale

I link devono contenere la chiave (la parte dopo `#`). L'accesso a un account MEGA non è supportato.

## Installare

```bash
brew install --cask massan71/tap/loscaricone
```

Apple silicon e Intel. L'app ha una firma locale e non è notarizzata da Apple: il cask toglie la quarantena, così macOS la apre senza avvisi.

## Compilare

Serve Xcode con Swift 6.

```bash
./build.sh
```

Crea `dist/Lo Scaricone.app`. Con `UNIVERSAL=1 ./build.sh` funziona anche su Intel.

## Test

```bash
swift test
```

Usa un finto server MEGA. Per provare un link vero: `MEGA_LIVE_LINK='https://mega.nz/…' swift test --filter live`.

## Pubblicare una versione

Aggiorna `VERSION`, poi spingi il tag `v<versione>`: la CI esegue i test e crea la release. Il [tap](https://github.com/massan71/homebrew-tap) aggiorna da solo il cask entro circa un'ora; per farlo subito, avvia a mano il suo workflow "Aggiorna Lo Scaricone".

## Struttura

- `Sources/MegaKit`: protocollo, cifratura, download
- `Sources/LoScaricone`: interfaccia, coda, Safari, VPN, notifiche, aggiornamenti

## Licenza

[MIT](LICENSE).

Progetto indipendente, non affiliato a MEGA o NordVPN. Scarica solo contenuti che hai il diritto di scaricare.
