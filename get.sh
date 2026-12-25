#!/usr/bin/env bash
set -euo pipefail
umask 077

# Where everything comes from: the product's repository, and the address people run this script
# from (README shows it, a test keeps them equal). Changing the place is changing these two lines.
repository=odysseus-erp/community
script_url=https://raw.githubusercontent.com/odysseus-erp/odysseus-erp/main/get.sh
# Read whole before anything runs: this script usually arrives through a pipe its own commands could drain.
{
# The newest published release, unless --version names one.
version=
origin=
flavour=native
mode=direct
yes=false
dry_run=false
ai_programs=
page_sign_in=
say() { printf '%s / %s\n' "$1" "$2"; }
fail() { say "$1" "$2" >&2; exit 2; }
usage() {
  say 'الأمر ده بيثبّت أوديسيوس، ولو متثبّت بيحدّثه. كل الاختيارات دي مش لازمة:' 'Installs Odysseus, or updates the one installed here. Usage: get.sh [https://erp.example.com] [--version vX.Y.Z] [--docker] [--tunnel] [--ai-programs all|none|claude,codex,opencode] [--page-sign-in on|off] [--yes] [--dry-run]'
}
while (( $# )); do
  case $1 in
    --docker) flavour=docker ;;
    --tunnel) mode=tunnel ;;
    --yes) yes=true ;;
    --dry-run) dry_run=true ;;
    --version)
      (( $# >= 2 )) || fail 'اكتب رقم الإصدار بعد الاختيار.' 'Supply a release tag after --version.'
      version=$2; shift ;;
    --ai-programs)
      [[ $# -ge 2 && $2 =~ ^(all|none|(claude|codex|opencode)(,(claude|codex|opencode))*)$ ]] || fail 'بعد --ai-programs اكتب all أو none أو أسماء من claude,codex,opencode.' 'Supply all, none or a comma list of claude,codex,opencode after --ai-programs.'
      ai_programs=$2; shift ;;
    --page-sign-in)
      [[ $# -ge 2 && ( $2 == on || $2 == off ) ]] || fail 'بعد --page-sign-in اكتب on أو off.' 'Supply on or off after --page-sign-in.'
      page_sign_in=$2; shift ;;
    --help|-h) usage; exit 0 ;;
    --*) usage >&2; fail 'الاختيار ده مش معروف.' 'Unknown option.' ;;
    *) [[ -z $origin ]] || fail 'اكتب عنوان موقع واحد بس.' 'Supply only one HTTPS address.'; origin=$1 ;;
  esac
  shift
done
valid_version() { [[ $1 =~ ^v[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9.-]+)?$ ]]; }
[[ -z $version ]] || valid_version "$version" || fail 'رقم الإصدار مش مكتوب صح. مثال: v1.0.0.' 'Invalid release tag after --version (example: v1.0.0).'
[[ $flavour == native || -z $ai_programs$page_sign_in ]] || fail 'برامج الاشتراك بتشتغل مع التثبيت المباشر بس، مش مع Docker.' '--ai-programs and --page-sign-in work with the direct installation only, not with --docker.'
[[ $(uname -s) == Linux ]] || fail 'شغّل الأمر على سيرفر لينكس.' 'Use a Linux server.'
[[ $(id -u) == 0 ]] || fail 'شغّل الأمر من حسابك العادي باستعمال sudo.' 'Run from your ordinary user account with sudo.'
if [[ -z ${SUDO_USER:-} || ${SUDO_USER:-} == root ]]; then
  fail 'ادخل بحساب مستخدم عادي وشغّل الأمر باستعمال sudo، وده ضروري لاختيار Docker.' 'Use an ordinary user account and sudo; the Docker flavour needs SUDO_USER, not a root login.'
fi
[[ $(id -u "$SUDO_USER") != 0 ]] || fail 'الحساب لازم يكون مستخدم عادي.' 'SUDO_USER must be an ordinary user.'
case $(uname -m) in
  x86_64|aarch64|arm64) ;;
  *) fail 'الجهاز لازم يكون بمعالج ٦٤ بت مدعوم.' 'Use x86_64 or arm64.' ;;
esac
# Test-only filesystem prefix and os-release override; never set these in production.
root=${ODYSSEUS_BOOTSTRAP_ROOT:-}
os_release=${ODYSSEUS_OS_RELEASE:-/etc/os-release}
[[ -r $os_release ]] || fail 'مش قادر أحدد نسخة أوبونتو.' 'Cannot read os-release; use Ubuntu 22.04/24.04/26.04 LTS.'
# This is a local administrator-owned file, never a downloaded shell fragment.
# shellcheck disable=SC1090
source "$os_release"
case ${ID:-}:${VERSION_ID:-} in
  ubuntu:22.04|ubuntu:24.04|ubuntu:26.04) ;;
  *) fail 'الأمر ده محتاج أوبونتو 22.04 أو 24.04 أو 26.04 LTS.' 'Use Ubuntu 22.04/24.04/26.04 LTS.' ;;
esac
[[ -d $root/run/systemd/system ]] && command -v systemctl >/dev/null ||
  fail 'شغّل الأمر على سيرفر فيه systemd شغال.' 'Use a server booted with systemd, not a container or chroot.'

# A stick with the release beside this file: nothing is asked of GitHub. Later updates come from there as usual.
stick=
if [[ -f ${BASH_SOURCE[0]:-} ]]; then
  here=$(readlink -f -- "${BASH_SOURCE[0]}")
  beside=("${here%/*}"/odysseus-v*.tar.gz)
  (( ${#beside[@]} == 1 )) || fail 'فيه أكتر من إصدار جنب الملف ده. سيب واحد بس.' 'More than one release lies beside this file; leave only one.'
  if [[ -f ${beside[0]} ]]; then
    stick=${beside[0]}
    on_stick=${stick##*/odysseus-}
    on_stick=${on_stick%.tar.gz}
    valid_version "$on_stick" && [[ -z $version || $version == "$on_stick" ]] || fail "الإصدار اللي جنب الملف ده هو $on_stick." "The release beside this file is $on_stick; run without --version."
    version=$on_stick
  fi
fi
tty_open() { { exec 3<>/dev/tty; } 2>/dev/null; }
typed_origin=$origin
valid_origin() {
  [[ $origin =~ ^https://([A-Za-z0-9.-]+|\[[0-9A-Fa-f:]+\])(:443)?$ ]] || return 1
  local host=${BASH_REMATCH[1]} label part
  local -a labels
  if [[ $host == \[* ]]; then
    host=${host:1:${#host}-2}
    [[ $host == *:* && $host != *:::* ]] || return 1
    [[ $host != :* || $host == ::* ]] && [[ $host != *: || $host == *:: ]] || return 1
    part=${host/::/}
    [[ $part != *::* ]] || return 1
    IFS=: read -ra labels <<< "$host"
    local count=0
    for label in "${labels[@]}"; do
      [[ -z $label ]] && continue
      (( ${#label} <= 4 )) || return 1
      count=$((count + 1))
    done
    if [[ $host == *::* ]]; then (( count < 8 ));
    else [[ $host != :* && $host != *: ]] && (( count == 8 )); fi
    return
  fi
  (( ${#host} <= 253 )) && [[ $host != .* && $host != *. && $host != *..* ]] || return 1
  IFS=. read -ra labels <<< "$host"
  for label in "${labels[@]}"; do
    (( ${#label} <= 63 )) && [[ $label =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$ ]] || return 1
  done
  if [[ $host =~ ^[0-9.]+$ ]]; then
    (( ${#labels[@]} == 4 )) || return 1
    for label in "${labels[@]}"; do (( ${#label} <= 3 && 10#$label <= 255 )) || return 1; done
  fi
}
[[ -z $origin ]] || valid_origin || fail 'اكتب عنوان يبدأ بـ https:// من غير مسار أو بيانات دخول، وعلى منفذ 443.' 'Supply an HTTPS origin without a path, credentials, query or fragment, using port 443.'

# A complete installation is updated. Anything half there is left to a person: it may be a shop's data.
incomplete() {
  fail "لقينا ملفات أوديسيوس في $1 بس التثبيت مش كامل. مش هنغيّر حاجة عشان بياناتك؛ راجع دليل التثبيت أو كلّم الدعم." "Found Odysseus files at $1, but not a complete installation. Nothing has been changed; see deploy/community/README.md."
}
user_home=
docker_home=
while IFS=: read -r account _ _ _ _ account_home _; do
  [[ $account_home == /* ]] || continue
  if [[ -e $root$account_home/.local/share/odysseus || -L $root$account_home/.local/share/odysseus ]]; then
    [[ $account == "$SUDO_USER" ]] || fail "أوديسيوس متثبّت هنا بـ Docker من حساب $account. ادخل بالحساب ده وشغّل نفس الأمر." "Odysseus is installed here with Docker by the account $account. Run the same command from that account. Nothing has been changed."
    docker_home=$root$account_home/.local/share/odysseus
  fi
  if [[ $account == "$SUDO_USER" ]]; then user_home=$account_home; fi
done < <(getent passwd)
[[ -n $user_home ]] || fail 'مش لاقيين مجلد حسابك. اطلب من مسؤول السيرفر يراجع الحساب.' 'Cannot find SUDO_USER home in the account database; ask the server administrator to repair the account.'
# An update that was cut in the middle is finished first, and only then does "installed" mean anything.
if [[ $dry_run == false && -f $root/opt/odysseus/update/phase ]]; then
  python3 -B "$root/opt/odysseus/update/update.py" recover native "$root/opt/odysseus/update"
elif [[ $dry_run == false && -n $docker_home && -f $docker_home/update/phase ]]; then
  runuser -u "$SUDO_USER" -g docker -- python3 -B "$docker_home/update/update.py" recover docker "$docker_home/update"
fi
installed_version=
installed_origin=
native_base=$root/opt/odysseus
native_state=$root/var/lib/odysseus
native_found=
for path in "$native_base" "$native_state" "$root"/etc/systemd/system/odysseus*; do
  [[ $path != */odysseus-docker-recover.service ]] || continue
  if [[ -e $path || -L $path ]]; then native_found=$path; break; fi
done
# A first installation that a dead line or a power cut stopped before its page ever answered: the same one is
# finished, setup code and all. Never a newer release over it: that is an update, with its backup.
if [[ -f $native_base/first-install ]]; then
  native_found=
  if [[ -L $native_base/current ]]; then version=$(readlink "$native_base/current"); version=${version##*/runtime-}; fi
fi
if [[ -n $native_found ]]; then
  [[ -z $docker_home ]] || incomplete "$native_found و $docker_home"
  [[ -L $native_base/current && -f $native_state/service.json && -f $root/etc/systemd/system/odysseus.service ]] || incomplete "$native_found"
  [[ $flavour == native ]] || fail 'أوديسيوس متثبّت هنا مباشر من غير Docker. شيل --docker وشغّل الأمر تاني عشان يتحدّث.' 'Odysseus is installed here directly, without Docker. Remove --docker and run again to update it.'
  installed_version=$(readlink "$native_base/current")
  installed_version=${installed_version##*/runtime-}
  installed_origin=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["OPERATIONAL_WEB_PUBLIC_ORIGIN"])' "$native_state/service.json") || incomplete "$native_state"
elif [[ -n $docker_home ]]; then
  [[ -f $docker_home/deployment/release && -f $docker_home/deployment/compose.env ]] || incomplete "$docker_home"
  flavour=docker
  installed_version=$(< "$docker_home/deployment/release")
  installed_origin=$(sed -n "s/^PUBLIC_ORIGIN='\(.*\)'$/\1/p" "$docker_home/deployment/compose.env")
fi
updating=false
if [[ -n $native_found$docker_home ]]; then
  updating=true
  valid_version "$installed_version" && [[ -n $installed_origin ]] || incomplete "${native_found:-$docker_home}"
  if [[ -n $typed_origin && $typed_origin != "$installed_origin" ]]; then
    fail "أوديسيوس شغال هنا على $installed_origin. التحديث مابيغيّرش العنوان؛ شغّل الأمر من غير عنوان، وتغيير العنوان ليه أمر لوحده في دليل التثبيت." "This installation uses $installed_origin. An update keeps the address: run without one, or use set-address to change it."
  fi
  [[ $mode == direct ]] || fail 'التحديث بيسيب طريقة الاتصال زي ما هي. شيل --tunnel وشغّل الأمر تاني.' 'An update keeps the connection mode. Remove --tunnel and run again.'
  origin=$installed_origin
elif [[ -z $origin ]]; then
  [[ $mode != tunnel ]] || fail 'النفق محتاج عنوان موقعك. ضيف مثلًا https://erp.example.com --tunnel، وجهّز النفق بمفتاحك.' '--tunnel requires an explicit HTTPS address; use https://erp.example.com --tunnel and configure your own tunnel.'
  origin=https://localhost
fi
# Reject custom layouts rather than overlooking an existing installation there.
for name in ODYSSEUS_INSTALL_DIRECTORY ODYSSEUS_STATE_DIRECTORY ODYSSEUS_SYSTEMD_DIRECTORY ODYSSEUS_SOURCE_DIRECTORY; do
  [[ -z ${!name:-} ]] || fail 'للمسارات الخاصة، استخدم دليل التثبيت المفصل.' 'Custom installation directories require the detailed installer procedure, not get.sh.'
done
docker_present=false
if command -v docker >/dev/null; then
  docker_present=true
  docker info >/dev/null 2>&1 || fail 'Docker موجود بس مش متاح. اطلب من مسؤول السيرفر يصلّحه وجرّب تاني.' 'Docker is installed but its daemon is unavailable; repair it before retrying. No packages will be installed.'
  containers=$(docker ps --all --quiet --filter label=com.docker.compose.project=odysseus) ||
    fail 'مش قادرين نتأكد من تثبيت Docker الموجود.' 'Cannot inspect existing Docker installations; nothing changed.'
  volumes=$(docker volume ls --quiet --filter label=com.docker.compose.project=odysseus) ||
    fail 'مش قادرين نتأكد من بيانات Docker الموجودة.' 'Cannot inspect existing Docker volumes; nothing changed.'
  [[ -n $docker_home || -z $containers && -z $volumes ]] || incomplete 'Docker'
fi

[[ $dry_run == true || -t 1 ]] || fail 'شغّل الأمر في شاشة أوامر من غير تسجيل أو تحويل للمخرجات.' 'Run with terminal output, without redirection or logging, to receive the setup code.'
# The code that opens a private repository: typed hidden, kept in a file only root reads, and read by
# curl from that file, so it is never in a command, the process list, the history or this output.
code_file=$root/etc/odysseus/download.conf
[[ ! -L $code_file ]] || incomplete "$code_file"
status=
ask_github() {  # address, answer file, config file
  local options=(--silent --show-error --location --proto '=https' --header 'Accept: application/vnd.github+json')
  [[ -z $3 || ! -f $3 ]] || options+=(--config "$3")
  status=$(curl "${options[@]}" --write-out '%{http_code}' -o "$2" "$1") ||
    fail 'مش قادرين نوصل لـ GitHub. اتأكد من النت على الجهاز ده وجرّب تاني.' 'Cannot reach GitHub. Check the internet connection of this machine, then retry. Nothing has been changed.'
}
open_repository() {
  local code try
  ask_github "https://api.github.com/repos/$repository" "$work/answer" "$code_file"
  [[ $status != 200 ]] || return 0
  [[ $status == 401 || $status == 404 || $status == 403 && -f $code_file ]] ||
    fail "GitHub رد برقم $status. استنى شوية وجرّب تاني." "GitHub answered $status. Wait a little, then retry. Nothing has been changed."
  [[ $dry_run == false ]] && tty_open ||
    fail 'النسخة دي محتاجة كود تحميل. شغّل الأمر من شاشة أوامر عشان يسألك عليه.' 'This download needs an access code. Run from a terminal, without --dry-run, to type it.'
  if [[ -f $code_file ]]; then say 'كود التحميل المتسجّل مابقاش شغال (خلص أو اتلغى).' 'The saved download code no longer works (expired or cancelled).' >&3; fi
  for try in 1 2 3; do
    say 'الصق كود التحميل اللي وصلك واضغط Enter. مش هيظهر وإنت بتكتبه:' 'Paste the download code and press Enter; it is not shown:' >&3
    IFS= read -rs code <&3 || code=
    printf '\n' >&3
    code=${code//[[:space:]]/}
    if [[ $code =~ ^[A-Za-z0-9_]{20,255}$ ]]; then
      printf 'header = "Authorization: Bearer %s"\n' "$code" > "$work/download.conf"
      code=
      ask_github "https://api.github.com/repos/$repository" "$work/answer" "$work/download.conf"
      if [[ $status == 200 ]]; then
        mkdir -p -m 755 "$root/etc/odysseus"
        mv -f "$work/download.conf" "$code_file"
        say 'الكود اتقبل واتحفظ على الجهاز ده للتحديثات الجاية.' 'Code accepted and kept on this machine for later updates.' >&3
        return 0
      fi
    fi
    code=
    say 'الكود ده مش شغال. انسخه تاني كامل، أو اطلب كود جديد من اللي بعتهولك.' 'That code does not work. Copy it again completely, or ask for a new one.' >&3
  done
  fail 'وقفنا من غير أي تغيير.' 'Stopped without changes.'
}
packages=()
installed() { [[ $(dpkg-query -W -f='${Status}' "$1" 2>/dev/null) == 'install ok installed' ]]; }
ubuntu_caddy() {
  local answer
  answer=$(apt-cache -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= policy caddy 2>/dev/null)
  [[ $answer =~ Candidate:[[:space:]]+([0-9][^[:space:]]*) ]] && printf '%s' "${BASH_REMATCH[1]}"
}
# Ubuntu updates itself in the background, most of all on a new machine: wait for it instead of failing.
apt_options=(-o DPkg::Lock::Timeout=900)
lists_fresh=false
refresh_lists() {
  local try
  [[ $lists_fresh == false ]] || return 0
  for try in 1 2 3 4 5 6; do
    if run apt-get "${apt_options[@]}" update; then lists_fresh=true; return 0; fi
    say 'أوبونتو بيحدّث نفسه أو النت وقف. هنجرّب تاني بعد شوية.' 'Ubuntu is updating itself, or the internet stopped. Trying again shortly.'
    sleep 20
  done
  fail 'مش قادرين نحدّث قايمة برامج أوبونتو. اتأكد من النت وجرّب تاني.' 'Ubuntu package lists could not be fetched. Check the internet connection, then retry. Nothing has been changed.'
}
run() {
  say 'الأمر:' 'Command:'
  printf '  '; printf '%q ' "$@"; printf '\n'
  if [[ $dry_run == false ]]; then "$@"; fi
}
need_package() { if ! installed "$1"; then packages+=("$1"); fi; }
work=
cleanup() { [[ -z $work ]] || rm -rf -- "$work"; }
trap cleanup EXIT
if [[ $dry_run == false || -z $version ]]; then work=$(mktemp -d /tmp/odysseus-bootstrap.XXXXXX); fi
if [[ -n $work ]]; then
  if [[ -z $stick ]]; then
    if ! command -v curl >/dev/null; then
      # Ubuntu Desktop comes without it.
      [[ $dry_run == false ]] || fail 'نزّل curl الأول بالأمر: sudo apt install curl' 'Install curl first: sudo apt install curl'
      refresh_lists
      run env DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 apt-get "${apt_options[@]}" install -y --no-install-recommends curl ca-certificates
    fi
    open_repository
  fi
  if [[ -z $version ]]; then
    ask_github "https://api.github.com/repos/$repository/releases/latest" "$work/release" "$code_file"
    [[ $status == 200 ]] || fail 'لسه مفيش إصدار منشور تنزّله.' "No published release was found (GitHub answered $status)."
    version=$(sed -n 's/^ *"tag_name": *"\([^"]*\)".*/\1/p' "$work/release")
    valid_version "$version" || fail 'آخر إصدار منشور رقمه مش مفهوم. كلّم الدعم.' 'The newest release has an unsupported tag. Report it to Odysseus support.'
  fi
fi
if [[ $updating == true ]]; then
  if [[ $version == "$installed_version" ]]; then
    say "عندك آخر نسخة ($version). مفيش حاجة تتعمل." "Version $version is already installed; nothing to do."
    exit 0
  fi
  # "~" sorts before the end of the word: v1.0.0-rc2 is older than v1.0.0.
  oldest=$(printf '%s\n' "${version/-/\~}" "${installed_version/-/\~}" | sort -V | head -n 1)
  [[ $oldest != "${version/-/\~}" ]] || fail "النسخة اللي عندك ($installed_version) أحدث من $version. الرجوع لنسخة أقدم مش متاح." "The installed version $installed_version is newer than $version; going back is refused."
fi
news=
if [[ $updating == true && -n $work && -z $stick ]]; then
  # What the releases themselves say, for every version this update passes through; never a reason to stop.
  ask_github "https://api.github.com/repos/$repository/releases?per_page=30" "$work/releases" "$code_file"
  if [[ $status == 200 ]]; then news=$(python3 - "$work/releases" "$installed_version" "$version" <<'NEWS' || true
import json, re, sys
def key(tag):
    number, _, pre = tag.lstrip("v").partition("-")
    return [int(part) for part in number.split(".")[:3]], pre == "", pre
old, new = sys.argv[2:4]
found = [r for r in json.load(open(sys.argv[1])) if re.fullmatch(r"v\d+\.\d+\.\d+(-.+)?", r["tag_name"]) and not r.get("draft")
         and key(old) < key(r["tag_name"]) <= key(new) and (not r.get("prerelease") or r["tag_name"] == new)]
for release in sorted(found, key=lambda r: key(r["tag_name"]), reverse=True):
    lines = ["".join(c for c in line if c.isprintable()).strip() for line in (release.get("body") or "").splitlines()]
    lines = [line for line in lines if line][:20]
    if lines:
        print(f"ايه الجديد في {release['tag_name']}:", *("  " + line for line in lines), sep="\n")
NEWS
  ); fi
fi

python_ready=false
if command -v python3 >/dev/null; then
  if python3 -c 'import sys; sys.exit(sys.version_info < (3, 12))'; then python_ready=true; fi
fi
if [[ $flavour == native ]]; then
  if [[ $python_ready == false ]] && { command -v python3 >/dev/null || [[ $VERSION_ID == 22.04 ]]; }; then
    fail 'التثبيت المباشر محتاج Python 3.12 أو أحدث. استخدم أوبونتو 24.04 أو جهّز بايثون بنفسك؛ مش هنضيف مصادر برامج خارجية.' 'Native installation needs Python 3.12+. Use Ubuntu 24.04 or provision Python 3.12+ with matching venv/pip yourself on 22.04; no third-party apt repositories are added.'
  fi
  if [[ $python_ready == false ]]; then packages+=(python3); fi
  if [[ $python_ready == false ]] || ! python3 -c 'import venv, ensurepip' >/dev/null 2>&1; then
    [[ $VERSION_ID != 22.04 ]] || fail 'جهّز venv مع نسخة بايثون اللي عندك الأول.' 'Provision matching venv for your Python 3.12+ on Ubuntu 22.04 first.'
    packages+=(python3-venv)
  fi
  if [[ $python_ready == false ]] || ! python3 -c 'import pip' >/dev/null 2>&1; then
    [[ $VERSION_ID != 22.04 ]] || fail 'جهّز pip مع نسخة بايثون اللي عندك الأول.' 'Provision matching pip for your Python 3.12+ on Ubuntu 22.04 first.'
    packages+=(python3-pip)
  fi
  for package in postgresql postgresql-client curl tar ca-certificates tzdata util-linux openssh-client; do need_package "$package"; done
  if [[ $mode == tunnel || $origin == https://localhost || $origin == https://localhost:443 ]]; then
    caddy_minor=6
    if [[ $mode == tunnel ]]; then caddy_minor=8; fi
    caddy_help="Install Caddy 2.$caddy_minor+ using the official Debian/Ubuntu package instructions at https://caddyserver.com/docs/install#debian-ubuntu-raspbian, verify caddy version, then rerun. get.sh never adds that repository."
    if command -v caddy >/dev/null; then
      caddy_version=$(caddy version)
    else
      # A machine installed today has not fetched Ubuntu's package lists yet: the answer is "(none)" until it does.
      if ! caddy_version=$(ubuntu_caddy); then
        if [[ $dry_run == true ]]; then caddy_version=2.$caddy_minor.0; else
          refresh_lists
          caddy_version=$(ubuntu_caddy) || fail 'مش لاقيين Caddy في مصادر أوبونتو. شغّل: sudo add-apt-repository universe وبعدين جرّب تاني.' "Ubuntu's own sources do not offer Caddy. Run: sudo add-apt-repository universe, then retry. Or: $caddy_help"
        fi
      fi
    fi
    [[ $caddy_version =~ ^v?([0-9]+)\.([0-9]+)\. ]] &&
      (( 10#${BASH_REMATCH[1]} > 2 || (10#${BASH_REMATCH[1]} == 2 && 10#${BASH_REMATCH[2]} >= caddy_minor) )) ||
      fail "التثبيت ده محتاج Caddy 2.$caddy_minor أو أحدث. ثبّته من دليل Caddy الرسمي لأوبونتو، واتأكد من النسخة وبعدين جرّب تاني." "This mode requires Caddy 2.$caddy_minor+. $caddy_help"
    if ! command -v caddy >/dev/null; then packages+=(caddy); fi
  fi
  installer=install-linux.sh
  arguments=(install "$origin" "$version")
  if [[ $updating == true ]]; then arguments[0]=upgrade
  else arguments+=(--ai-programs "${ai_programs:-all}"); ai_programs=; fi
  [[ -z $ai_programs ]] || arguments+=(--ai-programs "$ai_programs")
  [[ -z $page_sign_in ]] || arguments+=(--page-sign-in "$page_sign_in")
  [[ $yes == false ]] || arguments+=(--yes)
else
  if [[ $docker_present == false ]]; then
    packages+=(docker.io docker-compose-v2)
    for package in python3 curl tar ca-certificates util-linux; do need_package "$package"; done
  else
    docker compose version >/dev/null 2>&1 || fail 'جهّز Compose v2 بنفس طريقة تثبيت Docker عندك وبعدين جرّب تاني.' 'Install Compose v2 for your existing Docker distribution, then retry; get.sh will install nothing.'
    for tool in python3 curl tar flock; do
      command -v "$tool" >/dev/null || fail 'كمّل البرامج المطلوبة من دليل التثبيت وبعدين جرّب تاني.' "Existing Docker: missing $tool; install the documented prerequisites yourself. No packages will be installed."
    done
  fi
  installer=install.sh
  arguments=("$origin" "$version")
  if [[ $updating == true ]]; then arguments=(upgrade "${arguments[@]}"); fi
fi
url="https://api.github.com/repos/$repository/tarball/refs/tags/$version"
place='ننزّل الإصدار من GitHub'
if [[ -n $stick ]]; then url=$stick; place='ناخد الإصدار من الملف اللي جنب ده، من غير GitHub'; fi
if [[ $updating == true ]]; then
  say "هنحدّث أوديسيوس من $installed_version لـ $version على $origin. المحل بيقف دقايق أثناء التحديث، وبناخد نسخة احتياطية الأول." "Plan: update Odysseus $installed_version -> $version at $origin. The shop closes for a few minutes, after a backup."
  if [[ -n $news ]]; then printf '%s\n' "$news"; fi
else
  say "هنثبّت أوديسيوس $version على $origin. نجهّز البرامج الناقصة من مصادر أوبونتو، وبعدين $place." "Plan: install Odysseus $version at $origin: missing prerequisites from the configured Ubuntu apt sources, then the release $url."
fi
if (( ${#packages[@]} )); then
  say 'البرامج اللي هنثبّتها:' "Packages: ${packages[*]}"
else
  say 'كل البرامج المطلوبة موجودة؛ مش هنثبّت حزم جديدة.' 'All prerequisites are present; no packages will be installed.'
fi
if [[ $updating == false ]]; then
say 'المثبّت بيجهّز قاعدة البيانات والبرنامج والعاملين والنسخ الاحتياطي.' "The release's own installer sets up PostgreSQL, the app, workers and backups ($flavour, $mode)."
if [[ $flavour == native ]]; then
  say 'التثبيت المباشر هيشتغل بصلاحية المسؤول، والبرنامج بحساب أوديسيوس منفصل.' 'Installer user: root; services run as odysseus, under /opt/odysseus and /var/lib/odysseus.'
  if [[ $mode == direct && $origin != https://localhost && $origin != https://localhost:443 ]]; then
    say 'لازم تجهّز HTTPS بنفسك وتوصّله بالبرنامج على 127.0.0.1:8767؛ راجع دليل التثبيت.' 'Direct native mode requires your own HTTPS reverse proxy to 127.0.0.1:8767; see deploy/community/README.md.'
  fi
else
  say 'هنضيف حسابك لمجموعة Docker، ونشغّل المثبّت بحسابك بصلاحية المجموعة الجديدة فورًا.' "Installer user: $SUDO_USER, group docker, state $user_home/.local/share/odysseus. Docker group access grants administrative control of this host."
fi
if [[ $mode == direct && ( $origin == https://localhost || $origin == https://localhost:443 ) ]]; then
  say 'بعد التثبيت افتح https://localhost/app/setup على نفس الجهاز. Firefox هيفتحه من غير تحذير. الأجهزة التانية محتاجة عنوان على الشبكة أو دومين.' 'After installation open https://localhost/app/setup on this machine. Firefox opens it without a certificate warning; other devices need a network name or domain.'
fi
if [[ $mode == tunnel ]]; then
  say 'إنت اللي بتجهّز Cloudflare Tunnel بمفتاحك، وتوصّله بـ http://127.0.0.1:8080؛ الأمر مش بيثبّت cloudflared.' 'Configure your own Cloudflare Tunnel/token to http://127.0.0.1:8080; get.sh does not install or configure cloudflared.'
fi
say 'في الآخر هتشوف لينك الإعداد وكود بيظهر مرة واحدة. اكتبه في مكان آمن؛ متسجّلش شاشة الأوامر.' 'At the end: setup link and a once-shown code. Store it safely; do not redirect output or enable terminal logging.'
fi

if [[ $dry_run == false ]]; then
  if [[ $yes == false ]]; then
    tty_open || fail 'للموافقة من غير سؤال، ضيف --yes بعد مراجعة الخطة بـ --dry-run.' 'No terminal for confirmation; review --dry-run, then use --yes.'
    say 'نكمل؟ اكتب نعم أو yes للموافقة:' 'Continue? Type yes (or y):' >&3
    IFS= read -r answer <&3 || exit 2
    case $answer in نعم|yes|YES|y|Y) ;; *) fail 'وقفنا من غير أي تغيير.' 'Cancelled without changes.' ;; esac
  fi
fi
if (( ${#packages[@]} )); then
  refresh_lists
  run env DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 apt-get "${apt_options[@]}" install -y --no-install-recommends "${packages[@]}"
fi
if [[ $flavour == docker && $updating == false ]]; then
  if [[ $docker_present == false ]]; then run systemctl enable --now docker; fi
  if ! getent group docker >/dev/null; then run groupadd --system docker; fi
  run usermod -aG docker "$SUDO_USER"
fi
if [[ $dry_run == true ]]; then
  work=/tmp/odysseus-bootstrap.XXXXXX
  trap - EXIT
else
  if [[ -n $stick ]]; then cp -- "$stick" "$work/source.tar.gz"; status=200; else ask_github "$url" "$work/source.tar.gz" "$code_file"; fi
  [[ $status == 200 ]] || fail "الإصدار $version مش موجود، أو كود التحميل مش مسموح له. اتأكد من الرقم." "Release $version could not be downloaded (GitHub answered $status). Nothing has been changed."
  mkdir "$work/source"
  tar -xzf "$work/source.tar.gz" --strip-components=1 -C "$work/source" ||
    fail 'ملف الإصدار اتنقل ناقص أو تالف. انسخه أو نزّله تاني. مفيش حاجة اتغيّرت.' 'The release file is damaged or incomplete. Copy or download it again. Nothing has been changed.'
  [[ -f $work/source/deploy/community/$installer ]] || fail "ملفات الإصدار $version مش كاملة. كلّم الدعم." "Release $version is incomplete. Report it to Odysseus support."
  # The saved code stays root's; the release itself is public to this machine's accounts.
  chmod 755 "$work"
  chmod -R a+rX "$work/source"
fi
# An existing installation keeps its own connection mode.
clean_environment=(env -i "PATH=$PATH" "ODYSSEUS_REPOSITORY=$repository" "ODYSSEUS_SOURCE_DIRECTORY=$work/source")
if [[ $updating == false ]]; then clean_environment+=("ODYSSEUS_CONNECTION_MODE=$mode"); fi
# Questions the installer has go to the person's screen, never to the pipe this script came through.
input=/dev/null
if [[ $yes == false ]] && tty_open; then input=/dev/tty; fi
if [[ $flavour == docker ]]; then
  run runuser -u "$SUDO_USER" -g docker -- "${clean_environment[@]}" "HOME=$user_home" "USER=$SUDO_USER" "LOGNAME=$SUDO_USER" bash "$work/source/deploy/community/$installer" "${arguments[@]}" < "$input"
else
  run "${clean_environment[@]}" HOME=/root bash "$work/source/deploy/community/$installer" "${arguments[@]}" < "$input"
fi
[[ $dry_run == false ]] || exit 0
if [[ $flavour == docker ]]; then
  # The native installer writes its own; an ordinary account cannot. Root runs its own copy, never the account's file.
  mkdir -p -m 755 "$root/usr/local/lib/odysseus" "$root/usr/local/sbin" "$root/etc/systemd/system"
  shop=$user_home/.local/share/odysseus
  cp "$work/source/deploy/community/get.sh" "$root/usr/local/lib/odysseus/get.sh"
  cat > "$root/usr/local/sbin/odysseus" <<COMMAND
#!/bin/sh
# Written by get.sh for the Docker installation of $SUDO_USER.
case "\${1:-}" in
  update) shift; exec bash /usr/local/lib/odysseus/get.sh "\$@" ;;
  address) shift; exec runuser -u $SUDO_USER -g docker -- env HOME=$user_home python3 $shop/deployment/set-address.py docker "\$@" ;;
  version) exec cat $shop/deployment/release ;;
  password) exec runuser -u $SUDO_USER -g docker -- env HOME=$user_home docker compose --project-name odysseus --env-file $shop/deployment/compose.env --file $shop/deployment/compose.yaml exec app python -m tools.company_password_link --state /state --user "\${2:?اكتب اسم الدخول. Type the login name: sudo odysseus password NAME}" ;;
  *) echo 'sudo odysseus update | password LOGIN_NAME | address https://erp.example.com [direct|tunnel] | version'; exit 2 ;;
esac
COMMAND
  # The containers of a shop closed for an update stay closed after a power cut: this opens it again.
  cat > "$root/etc/systemd/system/odysseus-docker-recover.service" <<UNIT
[Unit]
Description=Odysseus in Docker: finish an update that was interrupted
ConditionPathExists=$shop/update/phase
After=docker.service
Requires=docker.service
[Service]
Type=oneshot
User=$SUDO_USER
Group=docker
Environment=HOME=$user_home
ExecStart=/usr/bin/python3 -B $shop/update/update.py recover docker $shop/update
TimeoutStartSec=1200
[Install]
WantedBy=multi-user.target
UNIT
  chmod 755 "$root/usr/local/lib/odysseus/get.sh" "$root/usr/local/sbin/odysseus"
  chmod 644 "$root/etc/systemd/system/odysseus-docker-recover.service"
  systemctl daemon-reload
  systemctl enable odysseus-docker-recover.service
fi
if [[ -n $news ]]; then printf '%s\n' "$news"; fi
say 'للتحديث بعد كده: sudo odysseus update' 'Later updates: sudo odysseus update'
exit 0
}
