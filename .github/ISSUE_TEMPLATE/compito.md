---
name: Compito
about: Un compito che un agente di AgentHub fa da solo (pilota automatico).
---

<!--
Modello per un compito che un agente fa da solo (pilota automatico).
Un ticket chiaro = meno tentativi a vuoto: ogni tentativo costa.
Quando e' pronto, aggiungi l'etichetta "agenthub: da fare" (e, se serve un
agente diverso da quello di default, "agenthub: agente <id>"): il pilota lo
prende alla prossima occasione. Si puo' creare anche da AgentHub, pagina
Compiti, con gli stessi campi.
-->

## Obiettivo

<!-- Cosa deve cambiare e perche', in poche frasi. Un solo risultato: se
sono due, sono due ticket. -->

## Dove (file o pagina)

<!-- I file da toccare, con il percorso completo di ogni file
(es. src/components/header.tsx, pagina /prodotti), non solo una
cartella. -->

## Fatto quando

<!-- Obbligatorio: senza questa sezione, o con la sezione vuota, il
pilota non prende il ticket e lo passa a "agenthub: serve una persona".
Come si verifica, di preferenza con il test da aggiungere (es. "un test
che apre la pagina e trova il nuovo pulsante"). Un controllo concreto,
non un giudizio come "e' utile" o "funziona bene": la revisione
automatica confronta la merge request con questo criterio. -->

## Dipende da

<!-- Facoltativo: se questo compito ha bisogno di un altro ticket gia'
entrato nel branch principale, scrivi qui "Dipende da #N" (piu' ticket:
"Dipende da #N e #M"). Il pilota non lo prende finche' #N non e' chiuso.
Un numero che non esiste viene ignorato. Altrimenti cancella questa
sezione. -->

## Cosa NON toccare

<!-- Facoltativo: file, comportamenti o testi da lasciare come sono.
Le zone rosse del progetto, decise in AgentHub, restano comunque fuori
dal pilota. -->
