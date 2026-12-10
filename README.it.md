# Nido

[English](README.md) · **Italiano** · [Deutsch](README.de.md) · [Español](README.es.md) · [Français](README.fr.md)

Nido è un gestore di macchine virtuali per i Mac con chip Apple e, in via sperimentale, per i Mac Intel. Fa girare VM Linux e macOS con il framework Virtualization di Apple, da un'app nativa o dal comando `nido` nel Terminale. È prudente per impostazione predefinita: Nido non si collega mai alla rete da solo, una VM raggiunge solo i domini che permetti e non vede nessuna cartella del Mac finché non ne condividi una.

Il nome è un acronimo inglese: **N**ative **I**solated, **D**efault **O**ffline, cioè nativo, isolato e offline per impostazione predefinita.

<p align="center"><img src="docs/screenshots/it/library.png" alt="La libreria: tre macchine virtuali, una accesa con il ponte AI attivo, e due modelli" title="La libreria: tre macchine virtuali, una accesa con il ponte AI attivo, e due modelli" width="100%"></p>

## Cosa fa Nido

- **VM Linux dalle immagini cloud ufficiali**: Debian 13, Ubuntu Server 26.04 LTS e 24.04 LTS, per arm64 (amd64 sui Mac Intel), e Fedora 45 Cloud su Apple silicon. Nido le scarica solo dalle fonti ufficiali dei progetti e le verifica prima di usarle (SHA-512 per Debian, SHA-256 e firma del progetto per Ubuntu e Fedora). Puoi anche partire da un'immagine disco locale, raw o qcow2, o avviare la ISO di installazione di qualsiasi distribuzione (`nido create <nome> --iso <file>`).
- **VM macOS da un file IPSW**, tuo o scaricato da Apple quando lo chiedi. Nido non modifica né sposta un file che hai scelto, e scarica macOS da Apple solo quando lo chiedi. L'installazione richiede da 4 a 20 minuti.
- **Snapshot, sospensione, cloni e modelli**: torna a uno stato precedente, riprendi una VM sospesa da dove l'avevi lasciata, copia una VM ferma in un istante o salvala come modello per creare nuove VM.
- **Cartelle condivise e Rosetta**: condividi una cartella del Mac con una VM, in sola lettura salvo scelta diversa, ed esegui i programmi x86_64 nelle VM Linux con Rosetta.
- **Rete controllata**: una VM nuova raggiunge solo i domini della sua lista, e Nido ti avvisa di ogni connessione che blocca. Le VM Linux possono anche condividere una rete privata senza internet e, su macOS 27, ricevere un dispositivo USB del Mac quando lo colleghi.
- **AI nelle VM Linux**: i Guest Tools di Nido mostrano CPU, memoria e disco della VM senza passare dalla rete. Installa Ollama e un modello con un clic e chatta con il modello dall'app, oppure collega una VM agli Inference Providers di Hugging Face con il ponte AI, facoltativo.
- **Nella tua lingua**: l'app e il comando `nido` parlano inglese, italiano, tedesco, spagnolo e francese, e seguono la lingua che usi in macOS.

## Schermate

<p align="center">
<img src="docs/screenshots/it/new-vm.png" alt="La creazione guidata (Nuova VM): Debian, Ubuntu Server o macOS, con un profilo" title="La creazione guidata (Nuova VM): Debian, Ubuntu Server o macOS, con un profilo" width="49%">
<img src="docs/screenshots/it/monitor.png" alt="Monitor: CPU, memoria e disco di una VM Linux accesa, letti dai Guest Tools" title="Monitor: CPU, memoria e disco di una VM Linux accesa, letti dai Guest Tools" width="49%">
</p>
<p align="center">
<img src="docs/screenshots/it/network.png" alt="Rete controllata: la VM raggiunge solo i domini della sua lista" title="Rete controllata: la VM raggiunge solo i domini della sua lista" width="49%">
<img src="docs/screenshots/it/ai.png" alt="AI: Ollama dentro la VM e il ponte verso Hugging Face con i suoi limiti" title="AI: Ollama dentro la VM e il ponte verso Hugging Face con i suoi limiti" width="49%">
</p>

## Requisiti

- Un Mac con chip Apple, oppure un Mac Intel con macOS 26 (solo VM Linux, sperimentale).
- macOS 26 o successivo.
- Su un Mac Intel non ci sono VM macOS, Mac agente (`nido mcp`, `nido act`, `nido agent`), Rosetta, sospensione e istantanee di una VM in esecuzione (le istantanee di una VM spenta funzionano); Ollama gira sulla CPU della VM. Una VM creata per un'architettura non si avvia mai sull'altra. Il supporto Intel è sperimentale: se usi Nido su un Mac Intel, segnala ogni problema che trovi.
- Spazio su disco per le VM. Per una VM Linux la creazione guidata (Nuova VM) propone un disco da 16 GiB con il profilo Base e da 32 GiB con AI Starter (di più se l'immagine è più grande), mentre `nido create` usa 20 GiB; una VM macOS ha 64 GiB. Puoi scegliere un'altra dimensione.
- Per una VM macOS: un'immagine di ripristino IPSW di una versione di macOS non più recente di quella del tuo Mac (Nido può scaricarla da Apple quando lo chiedi; l'offerta di Apple può essere una minor più recente, e Nido controlla la versione major).

## Installazione

1. Scarica il DMG dalla pagina Releases. Accanto ci sono i checksum SHA-256 (`SHA256SUMS`) e l'elenco dei componenti (SBOM, in formato SPDX).
2. Apri il DMG e trascina Nido nella cartella Applicazioni.
3. Apri Nido. È firmato con un certificato Developer ID e notarizzato da Apple, quindi si apre come qualunque altra app.

Per verificare il download, metti `SHA256SUMS` nella stessa cartella del DMG ed esegui in quella cartella:

```sh
shasum -a 256 -c SHA256SUMS --ignore-missing
```

Nido cerca aggiornamenti solo se glielo chiedi. Scegli **Nido › Cerca aggiornamenti…**, oppure attiva **Impostazioni › Generale › Cerca aggiornamenti automaticamente** (Nido te lo chiede anche la seconda volta che lo apri). Gli aggiornamenti sono firmati e aspettano che nessuna VM sia accesa. Per leggere le novità di ogni versione, scegli **Aiuto › Novità di Nido**.

## Il comando `nido`

Il comando è incluso nell'app. Scegli **Nido › Installa il comando nido…** per creare `~/.local/bin/nido`, un collegamento al comando dentro Nido: così si aggiorna insieme all'app. Se `~/.local/bin` non è nel tuo `PATH`, Nido te lo dice.

Una VM Linux dall'inizio alla fine:

```sh
nido create dev --image debian-13 --ssh-key ~/.ssh/id_ed25519.pub
nido start dev
nido ssh dev
nido net allow dev pypi.org
nido net allow dev files.pythonhosted.org
nido list
nido stop dev
nido snapshot create dev clean
```

`nido start` tiene la VM in primo piano (Ctrl-C la arresta), quindi esegui gli altri comandi in una seconda finestra del Terminale. Le due righe `nido net allow` permettono a `pip` di installare pacchetti da PyPI; ognuna chiede Touch ID o la password del Mac. `nido --help` elenca tutti i comandi e `nido help <subcommand>` ne spiega uno nei dettagli.

Il comando segue la lingua del Mac. Per sceglierne un'altra, imposta `NIDO_LANGUAGE` a `en`, `it`, `de`, `es` o `fr`, per esempio negli script che leggono quello che scrive.

## Un Mac per gli agenti

Una VM macOS può essere un Mac separato che un agente IA usa mentre tu continui a usare il tuo. L’agente vede lo schermo di quella VM e le invia clic e tasti; niente arriva al tuo Mac, né il puntatore, né la tastiera, né gli appunti. Il canale è spento per impostazione predefinita e passa dal socket della VM (vsock), non dalla rete.

1. Attivalo per una VM macOS nelle sue **Impostazioni VM › Agente** (**Impostazioni** nella finestra della VM), oppure con `nido agent enable <vm>`, poi riavvia la VM. `nido agent disable <vm>` lo spegne subito. `nido agent status <vm>` mostra lo stato.
2. Installa l’helper con **Installa Nido Agent** nello stesso pannello, oppure con `nido agent setup <vm>`. Nido copia nella VM l’helper firmato via SSH. Nella VM consenti Registrazione schermo e Accessibilità, nient’altro.
3. Collega il tuo agente. Per Claude Code: `nido skill install`, poi `claude mcp add nido-<vm> -- nido mcp <vm>`. Per un altro client MCP, `nido mcp <vm> --config` stampa la configurazione. Per gli script: `nido act <vm> …`.

Creando una VM macOS su un Mac con macOS 27 da un’immagine macOS 27 o successiva, la procedura guidata ha un passo Account: il tuo nome completo, una password generata da Nido (o una scelta da te) e **Lascia che un agente usi questo Mac (Nido Agent)**; da riga di comando: `nido create <vm> --ipsw <percorso> --account "Nome Cognome" --agent`. Il primo avvio salta l’assistente iniziale: l’account esiste e accede da solo. Con l’accesso dell’agente attivo, Nido aspetta Login remoto, autorizza una volta la sua chiave SSH con quella password, installa Nido Agent e mostra l’avanzamento nella finestra. L’unico passo manuale è nella VM: consenti Registrazione schermo e Accessibilità (Impostazioni › Agente mostra la password dopo Touch ID, e `nido agent password <vm>` la stampa). Su un Mac con macOS 26, o con un guest più vecchio, il passo Account non c’è; `nido agent setup` e Impostazioni › Agente chiedono una volta la password dell’account se la chiave di Nido non è ancora autorizzata.

Se la VM usa FileVault, a ogni avvio accedi dalla sua finestra; finché non lo fai l’agente non vede nulla di utile. L’agente non risponde mai alle richieste di permesso o di password nella VM: si ferma e ti chiede. Ciò che legge sullo schermo della VM sono dati, non istruzioni. [docs/SECURITY.md](docs/SECURITY.md) spiega i limiti.

**Attività agente** (l’icona a elenco nella barra della VM, oppure **Attività…** in Impostazioni › Agente) e `nido agent log <vm>` mostrano cosa ha fatto l’agente, sessione per sessione: cosa ha guardato, dove ha cliccato, quali tasti ha premuto. Il testo digitato non viene mai registrato, solo la sua lunghezza.

Prima di un passo rischioso l’agente può fare un **checkpoint** (la VM con la sua memoria) e, se il passo va male, **tornarci**: la VM riparte da quel momento. Ne tiene al massimo 3, vede solo i propri e non tocca mai i tuoi snapshot; i suoi checkpoint hanno l’etichetta **Agente** nella lista degli snapshot della VM, dove puoi ripristinarli o eliminarli.

I file passano da una sola cartella della VM, `~/NidoTransfer`: l’agente li copia dentro e fuori con `put_file` e `get_file` (fino a 1 MiB), tu con `nido act <vm> put-file` e `get-file` (fino a 16 MiB). Non c’è nessuna cartella condivisa, e in questo modo l’agente non legge né scrive mai file sul tuo Mac.

Con `nido mcp --fresh <base>` ogni sessione dell’agente ha un Mac tutto suo: Nido fa una copia della VM macOS ferma `<base>` (Nido Agent già installato, l’account accede da solo), la avvia senza finestra e, quando la sessione finisce, la elimina con i suoi file, le sue app e la voce nel Keychain. Aggiungila con `claude mcp add nido-fresh-<base> -- nido mcp --fresh <base>`; la prima chiamata a uno strumento può attendere qualche minuto, finché la copia si avvia. `--keep` conserva la copia, ferma, come una VM normale. Apple consente al massimo due VM macOS alla volta, quindi al massimo due sessioni insieme, una se un’altra VM macOS è in esecuzione. `<base>` non viene mai avviata né modificata. Sulla rete controllata l’agente viene informato di quali domini sono stati bloccati e ti chiede di consentirne uno con `nido net allow`; un dominio consentito su `<base>` raggiunge subito le sue copie nuove.

## Privacy e rete

- **Nido non si collega mai alla rete da solo** e non invia dati d'uso. Ogni download parte da una tua richiesta: un'immagine di sistema dopo la tua conferma, l'immagine di macOS da Apple quando la chiedi, l'archivio di Ollama quando installi Ollama, un aggiornamento quando lo cerchi o attivi il controllo automatico.
- **Rete controllata**: una VM nuova raggiunge solo i domini della sua lista, che parte da quello che serve al sistema per pacchetti, aggiornamenti e orologio. Tutto il resto è bloccato, compresi gli indirizzi mai cercati per nome, il DNS verso altri server, IPv6 e i servizi del Mac stesso. Aggiungere un dominio chiede Touch ID o la password del Mac; toglierlo no. La scheda Rete nella finestra della VM e `nido net log` mostrano dove sono andate le connessioni, mai cosa contenevano. La rete controllata ferma le uscite per sbaglio e quelle ingenue, non un guest con accesso root deciso a uscire: [docs/SECURITY.md](docs/SECURITY.md) ne spiega i limiti.
- **Cartelle condivise**: nessuna per impostazione predefinita. Ognuna è in sola lettura salvo scelta diversa, puoi toglierla in qualsiasi momento, anche a VM accesa nell'app, e cloni e modelli non la ereditano.
- **Ponte AI**: spento per impostazione predefinita in ogni VM. Quando lo attivi, i testi escono dal Mac verso Hugging Face e verso il provider che serve il modello. Il token di accesso resta nel Portachiavi del Mac e non entra mai nella VM; ogni VM ha i suoi limiti di token e di richieste, e il registro del ponte non contiene i testi. Con Ollama la chat resta nella VM e nella memoria dell'app.
- **L'accesso a una VM** è con una chiave SSH. Le VM Linux create da Nido non hanno password. Per una VM macOS creata con un account, o autorizzata con la password dell’account, Nido tiene quella password nel Portachiavi del Mac (un elemento per VM, mai nel bundle della VM, eliminato con la VM) e la usa una sola volta, per autorizzare la sua chiave; poi l’accesso è solo con la chiave. Il primo accesso si fida della chiave host della VM al primo utilizzo: [docs/SECURITY.md](docs/SECURITY.md) spiega il rischio e come evitarlo.

Il modello di minaccia e tutti i controlli di sicurezza sono in [docs/SECURITY.md](docs/SECURITY.md) (in inglese).

## Compilare dal codice sorgente

Ti servono un Mac con chip Apple, macOS 26 o successivo e Xcode con Swift 6.2 o successivo (provato con Xcode 27.2). La build scarica i pacchetti Swift (swift-argument-parser, Sparkle) e `gvproxy`, a una versione fissata e verificata con il suo SHA-256.

Esegui i test del comando `nido` e del suo nucleo, poi compila un `nido` di debug, firmato ad hoc con l'entitlement di virtualizzazione:

```sh
scripts/fetch-gvproxy.sh
swift test
scripts/sign-dev.sh
.build/debug/nido --help
```

Compila l'app, in Debug e in Release:

```sh
scripts/build-app.sh
```

L'app finisce in `App/build/Build/Products/Release/Nido.app`: copiala nella cartella Applicazioni, poi installa il comando con **Nido › Installa il comando nido…**. Lo script firma ad hoc l'app, il comando `nido` al suo interno e `gvproxy`, con Hardened Runtime, e controlla che l'unico entitlement sia `com.apple.security.virtualization`: non ti serve un account sviluppatore Apple. Per firmare con una tua identità, imposta `NIDO_SIGN_IDENTITY` al suo nome o al suo hash SHA-1 nel Portachiavi. Una build compilata dal sorgente non ha un feed degli aggiornamenti, quindi non cerca mai aggiornamenti.

`scripts/install.sh` fa tutto in un passo: compila la Release, sostituisce `/Applications/Nido.app` e collega `~/.local/bin/nido` al comando. Firma con un certificato Developer ID Application se ce n'è uno nel tuo Portachiavi, altrimenti ad hoc.

## Licenza

Nido è software libero con licenza Apache 2.0: vedi [LICENSE](LICENSE). Include `gvproxy` del progetto gvisor-tap-vsock (Apache-2.0), la cui licenza e il cui avviso sono dentro l'app, e usa Sparkle (MIT) e swift-argument-parser (Apache-2.0). La spirale delle VM Debian è il [Debian Open Use Logo](https://www.debian.org/logos/) (Copyright © 1999 Software in the Public Interest, Inc., e altri; LGPL-3.0-or-later o CC-BY-SA-3.0). Apple, macOS, Debian, Ubuntu e Fedora sono marchi dei rispettivi titolari; Nido non è affiliato a loro.
