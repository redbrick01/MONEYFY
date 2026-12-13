const platforms = [
  {
    name: 'Windows',
    format: 'ZIP · x64',
    file: 'moneyfy-windows-x64.zip',
    detail: 'Windows 64비트 PC용 데스크톱 앱입니다.',
    guide:
      'ZIP 파일의 압축을 모두 풀고 폴더 안의 moneyfy.exe를 실행하세요. DLL 파일과 data 폴더도 함께 보관하세요.',
  },
  {
    name: 'macOS',
    format: 'ZIP · Apple Silicon',
    file: 'moneyfy-macos-arm64.zip',
    detail: 'Apple Silicon Mac용 앱입니다. 이 빌드는 Apple 공증을 받지 않았습니다.',
    guide:
      'ZIP을 열고 Moneyfy.app을 응용 프로그램 폴더로 옮기세요. macOS 보안 정책에 따라 실행이 제한될 수 있습니다.',
  },
  {
    name: 'Linux',
    format: 'TAR.GZ · x86_64',
    file: 'moneyfy-linux-x64.tar.gz',
    detail: 'Ubuntu 24.04 환경에서 빌드한 Linux 데스크톱 앱입니다.',
    guide: '새 폴더에 압축을 풀고 그 안에서 ./moneyfy를 실행하세요. GTK 3와 libsecret이 필요합니다.',
  },
  {
    name: 'Android',
    format: 'APK',
    file: 'moneyfy-android.apk',
    detail: 'Android 기기에 직접 설치하는 서명된 앱입니다.',
    guide:
      '기기에서 APK를 열고 Android 설치 안내를 따르세요. 기존 앱과 별도로 설치됩니다. 기존 앱에서 동기화를 마친 뒤 같은 계정으로 로그인하세요.',
  },
  {
    name: 'iOS',
    format: 'iOS',
    detail:
      '현재 iPhone과 iPad용 설치 파일은 제공하지 않습니다. 아래 주소를 복사해 다른 기기에서 열어 보세요.',
  },
];
const byId = (id) => document.getElementById(id);
const userAgent = navigator.userAgent;
const detected =
  /iPhone|iPad|iPod/.test(userAgent) || (/Mac/.test(userAgent) && navigator.maxTouchPoints > 1)
    ? 'iOS'
    : /Android/.test(userAgent)
      ? 'Android'
      : /Mac/.test(userAgent)
        ? 'macOS'
        : /Linux/.test(userAgent)
          ? 'Linux'
          : 'Windows';
let current = platforms.find((platform) => platform.name === detected);
let assets = [];
let state = 'loading';
const repository = 'redbrick01/MONEYFY';
const releaseUrl = 'https://github.com/' + repository + '/releases';
const releaseTag = /^v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(-build\.(0|[1-9]\d*))?$/;
let tag;

function updatePackage() {
  byId('format').textContent = current.format;
  byId('platform').textContent = current.name;
  byId('detail').textContent = current.detail;
  byId('guide').hidden = !current.guide;
  byId('instructions').textContent = current.guide || '';
  const asset =
    current.file && assets.find((item) => item?.name === current.file && item.state === 'uploaded');
  const fallback = state === 'error' && current.file;
  const action = document.createElement(asset || fallback ? 'a' : 'span');
  if (asset || fallback) {
    action.className = fallback ? 'jump' : 'primary';
    action.href = asset ? releaseUrl + '/download/' + tag + '/' + current.file : releaseUrl;
    action.textContent = asset ? current.name + ' 다운로드' : '릴리스에서 확인';
  } else {
    action.className = 'state';
    action.textContent = !current.file
      ? '공개 설치 파일 없음'
      : state === 'loading'
        ? '확인 중'
        : '이 기기용 설치 파일을 준비 중입니다';
  }
  byId('action').replaceChildren(action);
  if (state === 'error') {
    const retry = document.createElement('button');
    retry.className = 'secondary';
    retry.textContent = '다시 시도';
    retry.onclick = loadRelease;
    byId('action').prepend(retry);
  }
}

for (const platform of platforms) {
  const label = document.createElement('label');
  const input = document.createElement('input');
  input.type = 'radio';
  input.name = 'platform';
  input.checked = current === platform;
  input.addEventListener('change', () => {
    current = platform;
    byId('guide').open = false;
    updatePackage();
  });
  const name = document.createElement('span');
  name.textContent = platform.name;
  label.append(input, name);
  byId('choices').append(label);
}
updatePackage();

async function loadRelease() {
  state = 'loading';
  byId('status').textContent = '최신 버전 확인 중';
  updatePackage();
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 10000);
  try {
    const response = await fetch('https://api.github.com/repos/' + repository + '/releases/latest', {
      signal: controller.signal,
    });
    if (response.status === 404) {
      state = 'empty';
      byId('status').textContent = '첫 릴리스 준비 중';
    } else {
      if (!response.ok) throw new Error('Release lookup failed');
      const release = await response.json();
      if (
        release.draft !== false ||
        release.prerelease !== false ||
        typeof release.tag_name !== 'string' ||
        !releaseTag.test(release.tag_name) ||
        !Array.isArray(release.assets)
      )
        throw new Error('Invalid release');
      tag = release.tag_name;
      assets = release.assets;
      byId('version').textContent = tag;
      state = 'ready';
      byId('status').textContent = '최신 버전 · ' + release.tag_name;
    }
  } catch {
    state = 'error';
    byId('status').textContent = '최신 버전을 확인할 수 없습니다.';
  } finally {
    clearTimeout(timer);
  }
  updatePackage();
}
loadRelease();

byId('copy').onclick = async () => {
  const url = new URL(
    '#install',
    location.protocol === 'https:' ? location.href : 'https://moneyfy-three.vercel.app/',
  );
  url.search = '';
  try {
    await navigator.clipboard.writeText(url.href);
    byId('copy').textContent = '주소를 복사했어요';
    setTimeout(() => {
      byId('copy').textContent = '설치 페이지 주소 복사';
    }, 2500);
  } catch {
    const field = byId('address');
    field.hidden = false;
    field.value = url.href;
    field.focus();
    field.select();
  }
};
