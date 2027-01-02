#!/bin/bash
# FLAME MMO – 30 dic 2026: il server si aggiorna DA SOLO dal ramo main (che cambia solo dopo il via dell'utente), senza GitHub Actions.
# Installazione, una volta sola, dalla Console di Hetzner come root (guida: tools/docs/server_automatico.md):
#   curl https://raw.githubusercontent.com/marfabri96-hub/flame-mmo-aggiornamenti/gh-pages/s | bash
# Poi gira ogni minuto (cron): se è cambiato server/ compila, salva la versione di prima, aggiorna, prova; se la prova fallisce
# rimette quella di prima. Se è cambiato il numero di versione scarica anche il gioco web. Esito pubblico: /aggiornamento.json
# Accesso a GitHub: chiave "deploy" di SOLA LETTURA, creata qui (auto/chiave), mai fuori dal server. Registro: auto/registro.log
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin${PATH:+:$PATH}
BASE=${BASE:-/opt/flame}; A=$BASE/auto; C=$A/codice; VERS=components/versione_gioco.gd
ORIGINE=${ORIGINE:-git@github.com:marfabri96-hub/flame-mmo-codice.git}; RAMO=${RAMO:-main}
PAGINA=${PAGINA:-https://raw.githubusercontent.com/marfabri96-hub/flame-mmo-aggiornamenti/gh-pages/s}
IMMAGINE=${IMMAGINE:-node:20-bookworm}
export GIT_SSH_COMMAND="ssh -i $A/chiave -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=yes -o UserKnownHostsFile=$A/github"

installa() {
  set -e
  [ "$(id -u)" = 0 ] && [ -f "$BASE/.env" ] || { echo "STOP: serve root sul server del gioco ($BASE)"; exit 1; }
  command -v git >/dev/null || { apt-get update -q; DEBIAN_FRONTEND=noninteractive apt-get install -y -q git; } </dev/null
  mkdir -p "$A"; chmod 700 "$A"
  [ -f "$A/chiave" ] || ssh-keygen -q -t ed25519 -N "" -C "server-flame-sola-lettura" -f "$A/chiave"
  # identità di GitHub presa da GitHub stesso via HTTPS
  curl -fsSL "${META:-https://api.github.com/meta}" | python3 -c 'import sys,json; [print("github.com",k) for k in json.load(sys.stdin)["ssh_keys"]]' > "$A/github.nuovo"
  grep -q ssh-ed25519 "$A/github.nuovo"; mv "$A/github.nuovo" "$A/github"
  curl -fsSL "$PAGINA" -o "$BASE/auto.sh.nuovo"; bash -n "$BASE/auto.sh.nuovo"; grep -q '^# FINE auto.sh$' "$BASE/auto.sh.nuovo"
  mv "$BASE/auto.sh.nuovo" "$BASE/auto.sh"
  cp "$A/chiave.pub" "$BASE/sito/chiave.txt"; chmod 644 "$BASE/sito/chiave.txt"
  echo "* * * * * root bash $BASE/auto.sh giro >> $A/registro.log 2>&1" > /etc/cron.d/flame_auto
  echo; echo "FATTO. Ora apri dal telefono:  flamemmorpg.com/chiave.txt"
}

scrivi() { printf '%s' "$2" > "$A/$1.nuovo" && mv "$A/$1.nuovo" "$A/$1"; }
leggi() { cat "$A/$1" 2>/dev/null || true; }
esito() {   # testo: quello che si legge da fuori (niente segreti)
  echo "$(date -u +%FT%TZ) $1"
  printf '{"esito":"%s","ora":"%s","server":"%s","web":"%s","versione":%s}\n' "$1" "$(date -u +%FT%TZ)" "$(leggi server)" "$(leggi web)" "$(leggi versione | grep -E '^[0-9]+$' || echo 0)" \
    > "$BASE/sito/.agg" && chmod 644 "$BASE/sito/.agg" && mv "$BASE/sito/.agg" "$BASE/sito/aggiornamento.json"
}
metti() {   # copia i file di produzione da $1 (gli script con mv: uno potrebbe essere in uso; gli altri sul posto: sono montati)
  local f
  for f in docker-compose.yml Caddyfile nakama.yml; do cat "$1/$f" > "$BASE/$f" || return 1; done
  for f in "$1"/*.sh; do cp "$f" "$BASE/.sh.nuovo" && mv "$BASE/.sh.nuovo" "$BASE/$(basename "$f")" || return 1; done
  cp -r "$1/sito/." "$BASE/sito/" && mkdir -p "$BASE/moduli" && cat "$1/index.js" > "$BASE/moduli/index.js"
}
prova() {   # il server risponde da fuori, fa entrare un account di prova e serve la pagina
  local d k a t i
  d=$(sed -n 's/^DOMINIO=//p' "$BASE/.env"); k=$(sed -n 's/^SERVER_KEY=//p' "$BASE/.env"); a=${CONTROLLO_API:-https://api.$d}
  for i in $(seq 1 30); do curl -fsS -m 10 "$a/healthcheck" >/dev/null 2>&1 && break; sleep 2; done
  t=$(curl -fsS -m 15 -u "$k:" -H 'Content-Type: application/json' -d '{"id":"prova-ci-flame-0001","vars":{"versione":"99999"}}' \
    "$a/v2/account/authenticate/device?create=true" | python3 -c 'import sys,json;print(json.load(sys.stdin)["token"])') || return 1
  curl -fsS -m 15 -H "Authorization: Bearer $t" -H 'Content-Type: application/json' -d '""' "$a/v2/rpc/ping" >/dev/null || return 1
  curl -fsS -m 15 "${CONTROLLO_SITO:-https://flamemmorpg.com}/stato.json" | python3 -c 'import sys,json; assert json.load(sys.stdin)["ok"]' || return 1
}
compila() {   # in un contenitore a parte: niente chiavi né dati del gioco lì dentro
  rm -rf "$A/nuovo" "$A/lavoro"; mkdir -p "$A/lavoro" && cp -r "$C/server/." "$A/lavoro/" || return 1
  docker run --rm --memory 1500m ${DOCKER_EXTRA:-} -v "$A/lavoro:/w" -w /w -e GIT_CONFIG_COUNT=1 \
    -e GIT_CONFIG_KEY_0=url.https://github.com/.insteadOf -e GIT_CONFIG_VALUE_0=ssh://git@github.com/ \
    "$IMMAGINE" sh -c "rm -rf build && npm ci --no-audit --no-fund && npm run build" || return 1
  [ "$(stat -c %s "$A/lavoro/build/index.js" 2>/dev/null || echo 0)" -gt 50000 ] || return 1
  cp -r "$A/lavoro/produzione" "$A/nuovo" && cp "$A/lavoro/build/index.js" "$A/nuovo/index.js" && rm -rf "$A/lavoro"
}
aggiorna_server() {   # $1 = impronta di server/
  local n
  if ! compila; then
    [ "$(leggi tentata)" = "$1" ] || { scrivi tentata "$1"; scrivi tentativi 0; }
    n=$(( $(leggi tentativi | grep -E '^[0-9]+$' || echo 0) + 1 )); scrivi tentativi $n      # la rete può mancare: 10 tentativi, il gioco non è toccato
    [ $n -ge 10 ] && { scrivi scartato "$1"; scrivi tentativi 0; }
    esito "compilazione non riuscita ($n di 10): resta la versione di prima"; return 1
  fi
  scrivi tentativi 0
  rm -rf "$A/prima"; mkdir -p "$A/prima"
  (cd "$BASE" && cp docker-compose.yml Caddyfile nakama.yml ./*.sh "$A/prima/" && cp -r sito "$A/prima/sito" && cp moduli/index.js "$A/prima/index.js") \
    || { scrivi scartato "$1"; esito "copia di sicurezza non riuscita: non aggiorno"; return 1; }
  rm -f "$A"/prima/sito/{aggiornamento.json,chiave.txt}
  if metti "$A/nuovo" && bash "$BASE/aggiorna.sh" && prova; then
    if [ -f "$C/server/produzione/chiavi_ssh.pub" ] && [ -z "${SENZA_SSH:-}" ] && grep -q '^ssh-ed25519 ' "$C/server/produzione/chiavi_ssh.pub"; then
      (umask 077; mkdir -p /root/.ssh; grep '^ssh-' "$C/server/produzione/chiavi_ssh.pub" > /root/.ssh/authorized_keys.nuovo && mv /root/.ssh/authorized_keys.nuovo /root/.ssh/authorized_keys)
    fi
    scrivi server "$1"; esito "server aggiornato"; return 0
  fi
  scrivi scartato "$1"
  if metti "$A/prima" && bash "$BASE/aggiorna.sh" && prova; then esito "prova fallita: rimessa la versione di prima"; else esito "ATTENZIONE: prova fallita anche dopo il ritorno indietro"; fi
  return 1
}
giro() {
  exec 9> "$A/.blocco"; flock -n 9 || exit 0
  [ "$(stat -c %s "$A/registro.log" 2>/dev/null || echo 0)" -gt 2000000 ] && tail -c 200000 "$A/registro.log" > "$A/reg" && cat "$A/reg" > "$A/registro.log" && rm -f "$A/reg"
  local h s v
  h=$(timeout 40 git ls-remote "$ORIGINE" "refs/heads/$RAMO" 2>/dev/null | cut -f1)
  [ -n "$h" ] || exit 0                                    # chiave non ancora accettata o GitHub irraggiungibile: al prossimo minuto
  rm -f "$BASE/sito/chiave.txt"
  [ "$h" = "$(leggi visto)" ] && exit 0
  [ -d "$C/.git" ] || { rm -rf "$C"; git init -q "$C"; git -C "$C" remote add origin "$ORIGINE"; git -C "$C" config remote.origin.promisor true; git -C "$C" config remote.origin.partialclonefilter blob:none; git -C "$C" sparse-checkout set --no-cone "/server/" "/$VERS"; }
  timeout 300 git -C "$C" fetch -q --depth 1 --filter=blob:none origin "$h" && timeout 300 git -C "$C" checkout -qf --detach "$h" || { echo "$(date -u +%FT%TZ) codice non scaricato: riprovo"; exit 0; }
  s=$(git -C "$C" rev-parse "$h:server"); v=$(git -C "$C" rev-parse "$h:$VERS")
  if [ "$s" != "$(leggi server)" ]; then
    [ "$s" = "$(leggi scartato)" ] && { scrivi visto "$h"; exit 0; }
    aggiorna_server "$s" || exit 0
  fi
  if [ "$v" != "$(leggi web)" ]; then                      # sempre DOPO il server
    if bash "$BASE/gioco_web.sh"; then scrivi web "$v"; scrivi versione "$(grep -o 'NUMERO := [0-9]*' "$C/$VERS" | grep -o '[0-9]*$')"; esito "gioco web aggiornato"
    else esito "gioco web non scaricato: riprovo"; exit 0; fi
  fi
  scrivi visto "$h"
}
case "${1:-}" in
  giro) giro ;;
  prova) prova && echo "prova OK" ;;
  *) installa ;;
esac
exit
# FINE auto.sh
