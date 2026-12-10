# Nido

[English](README.md) · [Italiano](README.it.md) · [Deutsch](README.de.md) · **Español** · [Français](README.fr.md)

Nido es un gestor de máquinas virtuales para Mac con chip de Apple y, de forma experimental, para Mac Intel. Ejecuta VM Linux y macOS con el framework Virtualization de Apple, desde una app nativa o con el comando `nido` en Terminal. Es prudente por omisión: Nido nunca se conecta a la red por su cuenta, una VM solo llega a los dominios que tú permites y no ve ninguna carpeta del Mac hasta que compartas una.

El nombre significa **N**ative **I**solated, **D**efault **O**ffline: nativo, aislado y sin conexión por omisión. Y *nido* quiere decir lo mismo en italiano que en español.

<p align="center"><img src="docs/screenshots/es/library.png" alt="La biblioteca: tres máquinas virtuales, una en marcha con el puente de IA activo, y dos plantillas" title="La biblioteca: tres máquinas virtuales, una en marcha con el puente de IA activo, y dos plantillas" width="100%"></p>

## Qué hace Nido

- **VM Linux a partir de imágenes cloud oficiales**: Debian 13, Ubuntu Server 26.04 LTS y 24.04 LTS, para arm64 (amd64 en los Mac Intel), y Fedora 45 Cloud en Apple silicon. Nido las descarga solo de las fuentes oficiales de cada proyecto y las verifica antes de usarlas (SHA-512 en Debian; SHA-256 y la firma del proyecto en Ubuntu y Fedora). También puedes partir de una imagen de disco local, raw o qcow2, o arrancar la ISO de instalación de cualquier distribución (`nido create <nombre> --iso <archivo>`).
- **VM macOS a partir de un archivo IPSW**, tuyo o descargado de Apple cuando lo pidas. Nido nunca modifica ni mueve un archivo que hayas elegido, y descarga macOS de Apple solo cuando lo pides. La instalación tarda entre 4 y 20 minutos.
- **Instantáneas, suspensión, clones y plantillas**: vuelve a un estado anterior, reanuda una VM suspendida justo donde la dejaste, copia una VM detenida en un instante o guárdala como plantilla para crear VM nuevas.
- **Carpetas compartidas y Rosetta**: comparte una carpeta del Mac con una VM, en solo lectura salvo que elijas otra cosa, y ejecuta programas x86_64 en las VM Linux con Rosetta.
- **Red controlada**: una VM nueva solo llega a los dominios de su lista, y Nido te avisa de cada conexión que bloquea. Las VM de Linux también pueden compartir una red privada sin internet y, en macOS 27, recibir un dispositivo USB del Mac cuando lo conectas.
- **IA en las VM Linux**: las Guest Tools de Nido muestran la CPU, la memoria y el disco de la VM sin pasar por la red. Instala Ollama y un modelo con un clic y chatea con él desde la app, o conecta una VM a los Inference Providers de Hugging Face mediante el puente de IA opcional.
- **En tu idioma**: la app y el comando `nido` hablan inglés, italiano, alemán, español y francés, y siguen el idioma que usas en macOS.

## Capturas de pantalla

<p align="center">
<img src="docs/screenshots/es/new-vm.png" alt="El asistente Nueva VM: Debian, Ubuntu Server o macOS, con un perfil" title="El asistente Nueva VM: Debian, Ubuntu Server o macOS, con un perfil" width="49%">
<img src="docs/screenshots/es/monitor.png" alt="Monitor: CPU, memoria y disco de una VM Linux en marcha, leídos por las Guest Tools" title="Monitor: CPU, memoria y disco de una VM Linux en marcha, leídos por las Guest Tools" width="49%">
</p>
<p align="center">
<img src="docs/screenshots/es/network.png" alt="Red controlada: la VM solo llega a los dominios de su lista" title="Red controlada: la VM solo llega a los dominios de su lista" width="49%">
<img src="docs/screenshots/es/ai.png" alt="IA: Ollama dentro de la VM y el puente a Hugging Face con sus límites" title="IA: Ollama dentro de la VM y el puente a Hugging Face con sus límites" width="49%">
</p>

## Requisitos

- Un Mac con chip de Apple, o un Mac Intel con macOS 26 (solo VM Linux, experimental).
- macOS 26 o posterior.
- En un Mac Intel no hay VM macOS, ni Mac agente (`nido mcp`, `nido act`, `nido agent`), ni Rosetta, ni suspensión ni instantáneas de una VM en marcha (las instantáneas de una VM detenida funcionan); Ollama se ejecuta en la CPU de la VM. Una VM creada para una arquitectura nunca arranca en la otra. La compatibilidad con Intel es experimental: si usas Nido en un Mac Intel, informa de cualquier problema que encuentres.
- Espacio en disco para las VM. Para una VM Linux, el asistente Nueva VM propone un disco de 16 GiB con el perfil Base y de 32 GiB con AI Starter (más si la imagen es mayor), y `nido create` usa 20 GiB; una VM macOS tiene 64 GiB. Puedes elegir otro tamaño.
- Para una VM macOS: una imagen de restauración IPSW de una versión de macOS que no sea más reciente que la de tu Mac (Nido puede descargarla de Apple cuando lo pidas; la oferta de Apple puede ser una versión menor más reciente, y Nido comprueba la versión mayor).

## Instalación

1. Descarga el DMG desde la página Releases. Junto a él se publican las sumas de control SHA-256 (`SHA256SUMS`) y la lista de componentes (SBOM, en formato SPDX).
2. Abre el DMG y arrastra Nido a la carpeta Aplicaciones.
3. Abre Nido. Está firmado con un certificado Developer ID y notarizado por Apple, así que se abre como cualquier otra app.

Para comprobar la descarga, pon `SHA256SUMS` en la misma carpeta que el DMG y ejecuta en esa carpeta:

```sh
shasum -a 256 -c SHA256SUMS --ignore-missing
```

Nido solo busca actualizaciones cuando tú se lo pides. Elige **Nido › Buscar actualizaciones…** o activa **Ajustes › General › Buscar actualizaciones automáticamente** (Nido también te lo pregunta la segunda vez que lo abres). Las actualizaciones están firmadas y esperan a que no haya ninguna VM en ejecución. Para ver qué ha cambiado en cada versión, elige **Ayuda › Novedades de Nido**.

## El comando `nido`

El comando viene incluido en la app. Elige **Nido › Instalar el comando nido…** para crear `~/.local/bin/nido`, un enlace al comando que está dentro de Nido; así se actualiza junto con la app. Si `~/.local/bin` no está en tu `PATH`, Nido te lo indica.

Una VM Linux de principio a fin:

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

`nido start` mantiene la VM en primer plano (Ctrl-C la detiene), así que ejecuta los demás comandos en una segunda ventana de Terminal. Las dos líneas `nido net allow` permiten que `pip` instale paquetes de PyPI; cada una pide Touch ID o la contraseña del Mac. `nido --help` muestra todos los comandos y `nido help <subcommand>` explica uno en detalle.

El comando usa el idioma del Mac. Para elegir otro, asigna a `NIDO_LANGUAGE` el valor `en`, `it`, `de`, `es` o `fr`, por ejemplo en scripts que leen su salida.

## Un Mac para agentes

Una VM de macOS puede ser un Mac aparte que un agente de IA maneja mientras tú sigues usando el tuyo. El agente ve la pantalla de esa VM y le envía clics y teclas; nada llega a tu Mac, ni el puntero, ni el teclado, ni el portapapeles. El canal está desactivado por defecto y pasa por el socket de la VM (vsock), no por la red.

1. Actívalo para una VM de macOS en sus **Ajustes de la VM › Agente** (**Ajustes** en la ventana de la VM), o con `nido agent enable <vm>`, y reinicia la VM. `nido agent disable <vm>` lo desactiva al instante. `nido agent status <vm>` muestra el estado.
2. Instala el ayudante con **Instalar Nido Agent** en el mismo panel, o con `nido agent setup <vm>`. Nido copia el ayudante firmado a la VM por SSH. En la VM permite Grabación de pantalla y Accesibilidad, nada más.
3. Conecta tu agente. Para Claude Code: `nido skill install` y después `claude mcp add nido-<vm> -- nido mcp <vm>`. Para cualquier otro cliente MCP, `nido mcp <vm> --config` imprime la configuración. Para scripts: `nido act <vm> …`.

Al crear una VM de macOS en un Mac con macOS 27 a partir de una imagen de macOS 27 o posterior, el asistente tiene un paso de cuenta: tu nombre completo, una contraseña que genera Nido (o una que elijas) y **Dejar que un agente use este Mac (Nido Agent)**; con el comando: `nido create <vm> --ipsw <ruta> --account "Nombre Apellido" --agent`. El primer arranque se salta el Asistente de Configuración: la cuenta existe e inicia sesión sola. Con el acceso del agente activado, Nido espera a la Sesión remota, autoriza su clave SSH una vez con esa contraseña, instala Nido Agent y muestra el progreso en la ventana. El único paso manual está en la VM: permitir Grabación de pantalla y Accesibilidad (Ajustes › Agente muestra la contraseña tras Touch ID, y `nido agent password <vm>` la imprime). En un Mac con macOS 26, o con un invitado más antiguo, no hay paso de cuenta; `nido agent setup` y Ajustes › Agente piden una vez la contraseña de la cuenta si la clave de Nido aún no está autorizada.

Si la VM usa FileVault, inicia sesión desde su ventana en cada arranque; hasta entonces el agente no ve nada útil. El agente nunca responde a las solicitudes de permiso o contraseña de la VM: se detiene y te pregunta. Lo que lee en la pantalla de la VM son datos, no instrucciones. [docs/SECURITY.md](docs/SECURITY.md) explica los límites.

**Actividad del agente** (el icono de lista en la barra de la VM, o **Actividad…** en Ajustes › Agente) y `nido agent log <vm>` muestran lo que hizo el agente, sesión por sesión: qué miró, dónde hizo clic, qué teclas pulsó. El texto escrito nunca se registra, solo su longitud.

Antes de un paso arriesgado el agente puede crear un **punto de control** (la VM con su memoria) y, si el paso sale mal, **volver** a él: la VM se reinicia desde ese momento. Guarda como máximo 3, solo ve los suyos y nunca toca tus instantáneas; sus puntos de control llevan la etiqueta **Agente** en la lista de instantáneas de la VM, donde puedes restaurarlos o eliminarlos.

Los archivos pasan por una sola carpeta de la VM, `~/NidoTransfer`: el agente los copia dentro y fuera con `put_file` y `get_file` (hasta 1 MiB), tú con `nido act <vm> put-file` y `get-file` (hasta 16 MiB). No hay ninguna carpeta compartida, y por esta vía el agente nunca lee ni escribe archivos en tu Mac.

Con `nido mcp --fresh <base>` cada sesión del agente tiene un Mac propio: Nido hace una copia de la VM de macOS detenida `<base>` (Nido Agent ya instalado, la cuenta inicia sesión sola), la inicia sin ventana y, cuando la sesión termina, la elimina junto con sus archivos, sus apps y su elemento del llavero. Añádela con `claude mcp add nido-fresh-<base> -- nido mcp --fresh <base>`; la primera llamada a una herramienta puede esperar unos minutos mientras la copia arranca. `--keep` conserva la copia, detenida, como una VM normal. Apple permite como máximo dos VM de macOS a la vez, así que como máximo dos sesiones a la vez, una si otra VM de macOS está en ejecución. `<base>` nunca se inicia ni se modifica. En la red controlada el agente sabe qué dominios se bloquearon y te pide permitir uno con `nido net allow`; un dominio permitido en `<base>` llega al instante a sus copias nuevas.

## Privacidad y red

- **Nido nunca se conecta a la red por su cuenta** y no envía datos de uso. Cada descarga responde a una petición tuya: una imagen del sistema después de que la confirmes, la imagen de macOS de Apple cuando la pides, el archivo de Ollama cuando instalas Ollama, una actualización cuando la buscas o activas la búsqueda automática.
- **Red controlada**: una VM nueva solo llega a los dominios de su lista, que de entrada incluye lo que el sistema necesita para paquetes, actualizaciones y la hora. Todo lo demás se bloquea, incluidas las direcciones nunca resueltas por nombre, el DNS hacia otros servidores, IPv6 y los servicios del propio Mac. Añadir un dominio pide Touch ID o la contraseña del Mac; quitarlo, no. La pestaña Red de la ventana de la VM y `nido net log` muestran adónde fueron las conexiones, nunca lo que llevaban. La red controlada frena el tráfico accidental o ingenuo, no un sistema invitado con acceso root decidido a salir: [docs/SECURITY.md](docs/SECURITY.md) explica sus límites.
- **Carpetas compartidas**: ninguna por omisión. Cada una está en solo lectura salvo que elijas otra cosa, puedes quitarla en cualquier momento, incluso con la VM en ejecución en la app, y los clones y las plantillas no la heredan.
- **Puente de IA**: desactivado por omisión en cada VM. Cuando lo activas, los textos salen del Mac hacia Hugging Face y hacia el proveedor que sirve el modelo. Tu token de acceso se queda en el Llavero del Mac y nunca entra en la VM; cada VM tiene sus propios límites de tokens y de solicitudes, y el registro del puente no guarda ningún contenido. Con Ollama, el chat se queda en la VM y en la memoria de la app.
- **El acceso a una VM** es con una clave SSH. Las VM Linux que crea Nido no tienen contraseña. En una VM de macOS creada con una cuenta, o autorizada con la contraseña de la cuenta, Nido guarda esa contraseña en el Llavero del Mac (un elemento por VM, nunca en el paquete de la VM, borrado con la VM) y la usa una sola vez, para autorizar su clave; después el acceso es solo con la clave. El primer acceso confía en la clave de host de la VM en el primer uso: [docs/SECURITY.md](docs/SECURITY.md) explica el riesgo y cómo evitarlo.

El modelo de amenazas y todos los controles de seguridad están en [docs/SECURITY.md](docs/SECURITY.md) (en inglés).

## Compilar desde el código fuente

Necesitas un Mac con chip de Apple, macOS 26 o posterior y Xcode con Swift 6.2 o posterior (probado con Xcode 27.2). La compilación descarga los paquetes de Swift (swift-argument-parser, Sparkle) y `gvproxy`, en una versión fija que se comprueba con su SHA-256.

Ejecuta las pruebas del comando `nido` y de su núcleo y, después, compila un `nido` de depuración, firmado ad hoc con el entitlement de virtualización:

```sh
scripts/fetch-gvproxy.sh
swift test
scripts/sign-dev.sh
.build/debug/nido --help
```

Compila la app, en Debug y en Release:

```sh
scripts/build-app.sh
```

La app queda en `App/build/Build/Products/Release/Nido.app`: cópiala a la carpeta Aplicaciones y, después, instala el comando con **Nido › Instalar el comando nido…**. El script firma ad hoc la app, el comando `nido` que lleva dentro y `gvproxy`, con Hardened Runtime, y comprueba que el único entitlement sea `com.apple.security.virtualization`: no necesitas una cuenta de desarrollador de Apple. Para firmar con una identidad propia, asigna a `NIDO_SIGN_IDENTITY` su nombre o su hash SHA-1 en el Llavero. Una compilación desde el código fuente no tiene feed de actualizaciones, así que nunca busca actualizaciones.

`scripts/install.sh` lo hace todo en un paso: compila la versión Release, sustituye `/Applications/Nido.app` y enlaza `~/.local/bin/nido` con el comando. Firma con un certificado Developer ID Application si tu Llavero tiene uno y, si no, ad hoc.

## Licencia

Nido es software libre con licencia Apache 2.0: consulta [LICENSE](LICENSE). Incluye `gvproxy` del proyecto gvisor-tap-vsock (Apache-2.0), cuya licencia y cuyo aviso van dentro de la app, y usa Sparkle (MIT) y swift-argument-parser (Apache-2.0). La espiral de las VM Debian es el [Debian Open Use Logo](https://www.debian.org/logos/) (Copyright © 1999 Software in the Public Interest, Inc., y otros; LGPL-3.0-or-later o CC-BY-SA-3.0). Apple, macOS, Debian, Ubuntu y Fedora son marcas de sus respectivos titulares; Nido no está afiliado a ellos.
