const tour = [
  [
    '목표 비중까지\n얼마나 더 모아야 할까요?',
    [
      'portfolio',
      '현재 비중',
      '전체 자산에서 주식은 43.1%, 인덱스 ETF는 20.5%를 차지해요. 원화와 달러를 합친 현금 비중은 6.4%예요.',
    ],
    [
      'targets',
      '목표 설정',
      '주식은 40%, 인덱스 ETF는 20%, 현금은 10%로 정했어요. 여섯 자산군의 목표를 합해 100%로 맞춰요.',
    ],
    [
      'balance',
      '조정 금액',
      '지금 총자산을 기준으로 현금이 584,504원 부족해요. 새로 저축하면 총자산도 늘어나요. 얼마를 더 모아야 10%가 될까요?',
    ],
  ],
  [
    '흩어진 계좌를 모으면\n지금 얼마일까요?',
    [
      'home',
      '총자산',
      '직접 등록한 현금, 주식, 펀드와 가상자산을 원화로 합산해요. 여섯 자산군의 총액은 16,160,038원이에요.',
    ],
    [
      'expanded',
      '자산 증감',
      '총자산 카드를 펼치면 어제나 지난달보다 얼마나 달라졌는지 확인할 수 있어요. 평가손익과 자산 증감을 구분해 보세요.',
    ],
  ],
  [
    '두 주를 팔면\n잔고가 어떻게 달라질까요?',
    [
      'holding',
      '보유 종목',
      '삼성전자 10주를 보유하고 있어요. 종목 상세에서 평가손익과 거래일별 종가를 확인해요. 종목 검색으로 미보유 종목의 시세와 투자지표도 볼 수 있어요.',
    ],
    [
      'sale',
      '매도 입력',
      '주당 80,000원에 2주를 팔면 8주가 남고 결제 계좌에 160,000원이 더해져요. 거래를 저장하기 전에 예상 잔고를 확인하세요.',
    ],
  ],
  [
    '지난달보다\n얼마나 더 모았을까요?',
    [
      'daily-10',
      '10월 31일',
      '10월 말 총자산은 14,729,407원이에요. 일별 기록에서 그날의 가격과 환율로 계산한 자산 구성을 확인하세요.',
    ],
    [
      'daily-11',
      '11월 30일',
      '11월 말 총자산은 16,004,642원이에요. 두 날짜 사이에 늘어난 1,275,235원을 그동안의 입출금 기록과 함께 살펴보세요.',
    ],
  ],
  [
    '내가 보유한 종목에\n어떤 소식이 있을까요?',
    [
      'market',
      '시장 뉴스',
      '로그인한 뒤 홈에서 뉴스를 열면 시장 흐름과 보유 종목 소식을 함께 읽을 수 있어요. 여기에 표시된 기사는 촬영용 예시예요.',
    ],
    [
      'company',
      '종목 뉴스',
      '종목을 누르면 그 회사의 주요 이슈와 요약이 펼쳐져요. 보유 종목 상세에서도 해당 주식이나 코인의 뉴스를 열 수 있어요.',
    ],
  ],
];
const $ = (id) => document.getElementById(id);
const tabs = Array.from(document.querySelectorAll('[role=tab]'));
const shot = $('shot');
let feature = 0,
  step = 0,
  revision = 0;
const pathFor = (name) => 'assets/screens/' + name + '.webp';

function selectFeature(index) {
  feature = index;
  tabs.forEach((tab, i) => {
    tab.tabIndex = i === index ? 0 : -1;
    tab.setAttribute('aria-selected', i === index);
  });
  $('panel').setAttribute('aria-labelledby', tabs[index].id);
  $('question').textContent = tour[index][0];
  $('steps').replaceChildren(
    ...tour[index].slice(1).map(([, title], i) => {
      const button = document.createElement('button');
      button.textContent = title;
      button.onclick = () => showStep(i);
      return button;
    }),
  );
  showStep(0);
}

function showStep(i) {
  const request = ++revision;
  step = i;
  const [file, title, description] = tour[feature][i + 1];
  Array.from($('steps').children).forEach((btn, j) => btn.setAttribute('aria-pressed', i === j));
  $('plan').open = false;
  $('plan').hidden = file !== 'balance';
  $('caption').textContent = description;
  $('retry-shot').hidden = true;
  $('zoom').disabled = true;
  shot.alt = tabs[feature].textContent.trim() + ' · ' + title;
  $('zoom').setAttribute('aria-label', shot.alt + ' 크게 보기');
  shot.style.opacity = 0;
  const next = new Image();
  if (request === 1) {
    shot.style.opacity = 1;
  }
  next.onload = () => {
    if (request !== revision) return;
    shot.src = next.src;
    shot.style.opacity = 1;
    $('zoom').disabled = false;
  };
  next.onerror = () => {
    if (request === revision) {
      shot.style.opacity = 0;
      $('retry-shot').hidden = false;
    }
  };
  next.src = pathFor(file);
}
tabs.forEach((tab, i) => {
  tab.id = 'feature-' + i;
  tab.setAttribute('aria-controls', 'panel');
  tab.onclick = () => selectFeature(i);
  tab.onkeydown = (event) => {
    const next = { ArrowLeft: i - 1, ArrowRight: i + 1, Home: 0, End: tabs.length - 1 }[event.key];
    if (next === undefined) return;
    event.preventDefault();
    tabs[(next + tabs.length) % tabs.length].focus();
  };
});
document.querySelectorAll('[data-go]').forEach((link) => {
  link.onclick = () => selectFeature(Number(link.dataset.go));
});
$('retry-shot').onclick = () => showStep(step);
selectFeature(0);

let start;
const viewer = $('zoom');
viewer.ontouchstart = (e) => {
  start = e.touches.length === 1 ? e.touches[0] : null;
};
viewer.ontouchmove = (e) => {
  if (e.touches.length !== 1) start = null;
};
viewer.ontouchend = (e) => {
  if (!start) return;
  const dx = e.changedTouches[0].clientX - start.clientX;
  const dy = e.changedTouches[0].clientY - start.clientY;
  start = null;
  if (Math.abs(dx) < 45 || Math.abs(dx) < Math.abs(dy) * 1.5) return;
  if (e.cancelable) e.preventDefault();
  const count = tour[feature].length - 1;
  showStep((step + (dx < 0 ? 1 : -1) + count) % count);
};
const modal = $('picture');
function enlarge([name, title, desc]) {
  $('photo-title').textContent = title + ' · 예시 화면';
  const img = modal.querySelector('img');
  img.src = pathFor(name);
  img.alt = title;
  modal.querySelector('p').textContent = desc;
  modal.showModal();
  modal.scrollTop = 0;
}
$('hero-zoom').onclick = () => enlarge(tour[1][1]);
viewer.onclick = () => enlarge(tour[feature][step + 1]);
modal.querySelector('button').onclick = () => modal.close();
modal.onclick = (e) => {
  if (e.target === modal) modal.close();
};

function calculate() {
  const amount = Number($('saving').value);
  const ratio = ((1031500 + amount) / (16160038 + amount)) * 100;
  $('amount').textContent = amount.toLocaleString('ko-KR') + '원';
  document.querySelector('.meter i').style.width = Math.min(100, (ratio / 15) * 100) + '%';
  $('result').textContent =
    '현금 비중 ' + ratio.toFixed(2) + '% · ' + (ratio >= 10 ? '목표 달성' : '목표 10% 미만');
}
$('saving').oninput = calculate;
calculate();

const visual = document.querySelector('.visual');
const motion = matchMedia('(hover: hover) and (pointer: fine) and (prefers-reduced-motion: no-preference)');
function movePreview(x, y) {
  visual.style.setProperty('--x', x);
  visual.style.setProperty('--y', y);
}
visual.addEventListener('pointermove', (event) => {
  if (!motion.matches || event.pointerType === 'touch') return;
  const box = visual.getBoundingClientRect();
  movePreview(
    ((event.clientX - box.left) / box.width - 0.5) * 2,
    ((event.clientY - box.top) / box.height - 0.5) * 2,
  );
});
visual.addEventListener('pointerleave', () => movePreview(0, 0));
motion.addEventListener('change', () => movePreview(0, 0));
