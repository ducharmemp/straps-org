const [seed, count] = process.argv.slice(2).map(Number);
let state = seed || 1;
const random = () => {
  state = (state * 48271) % 2147483647;
  return state / 2147483647;
};
const between = (low, high) => low + Math.floor(random() * (high - low + 1));
const ten = (power) => 10n ** BigInt(power);
const size = (value) => (value < 0n ? -value : value);

const UNIT = ten(150);
const SMALLER = ten(220);
const STEP = 200n;

const times = (a, b) => (a * b) / UNIT;
const over = (a, b) => (a * UNIT) / b;

function root(value) {
  if (value < 2n) return value;
  let guess = 1n << BigInt((value.toString(2).length + 1) >> 1);
  for (;;) {
    const following = (guess + value / guess) >> 1n;
    if (following >= guess) return guess;
    guess = following;
  }
}

function common_mean(a, b) {
  while (size(a - b) > 2n) [a, b] = [(a + b) >> 1n, root(a * b)];
  return a;
}

function circle() {
  let [a, b, rest, factor] = [UNIT, root((UNIT * UNIT) / 2n), UNIT / 4n, 1n];
  for (let round = 0; round < 10; round++) {
    const mean = (a + b) / 2n;
    b = root(a * b);
    rest -= factor * times(a - mean, a - mean);
    a = mean;
    factor *= 2n;
  }
  return over(times(a + b, a + b), 4n * rest);
}

const PI = circle();
const logarithm_of_large = (value) => over(PI, 2n * common_mean(UNIT, (4n * UNIT * UNIT) / value));
const LN2 = logarithm_of_large(UNIT << STEP) / STEP;

function plain_logarithm(above, below) {
  const shift = STEP - BigInt(above.toString(2).length - below.toString(2).length);
  const large = shift >= 0n ? ((above << shift) * UNIT) / below : (above * UNIT) / (below << -shift);
  return logarithm_of_large(large) - shift * LN2;
}

function logarithm([above, below]) {
  const gap = above - below;
  if (gap === 0n) return [0n, 1n];
  if (size(gap) * ten(20) > below) return [plain_logarithm(above, below), UNIT];
  const ratio = (gap * SMALLER) / (2n * below + gap);
  return [2n * (ratio + (ratio ** 3n) / (3n * SMALLER ** 2n) + (ratio ** 5n) / (5n * SMALLER ** 4n)), SMALLER];
}

const without_noise = (value) => (size(value) < ten(15) ? 0n : value);
const to_number = (value) => Number(value / ten(130)) / 1e20;
const from_number = (value) => BigInt(Math.round(value * 1e15)) * ten(135);

function exponential([above, below]) {
  const value = (above * UNIT) / below;
  const power = value / LN2;
  const rest = value - power * LN2;
  let out = from_number(Math.exp(to_number(rest)));
  for (let round = 0; round < 5; round++) out += times(out, rest - plain_logarithm(out, UNIT));
  return power >= 0n ? [out << power, UNIT] : [out, UNIT << -power];
}

function arc(value) {
  let halvings = 0n;
  while (size(value) > UNIT / 1000n) {
    value = over(value, UNIT + root(UNIT * (UNIT + times(value, value))));
    halvings++;
  }
  const square = times(value, value);
  let [sum, term, index] = [0n, value, 1n];
  while (term !== 0n) {
    sum += term / index;
    term = -times(term, square);
    index += 2n;
  }
  return sum << halvings;
}

function sine_and_cosine(angle) {
  angle %= 2n * PI;
  if (angle > PI) angle -= 2n * PI;
  if (angle < -PI) angle += 2n * PI;
  const is_far = size(angle) * 2n > PI;
  if (is_far) angle -= angle > 0n ? PI : -PI;
  let tangent = from_number(Math.tan(to_number(angle / 2n)));
  for (let round = 0; round < 5; round++) tangent -= times(arc(tangent) - angle / 2n, UNIT + times(tangent, tangent));
  const square = times(tangent, tangent);
  const sides = [over(2n * tangent, UNIT + square), over(UNIT - square, UNIT + square)];
  return sides.map((side) => without_noise(is_far ? -side : side));
}

function read(text) {
  const [digits, power] = text.split("e");
  return power >= 0 ? [BigInt(digits) * ten(power), 1n] : [BigInt(digits), ten(-power)];
}

function digits(length) {
  return Array.from({ length }, (_, index) => between(index === 0 ? 1 : 0, 9)).join("");
}

function number(low, high, has_sign = true) {
  const length = random() < 0.5 ? between(1, 6) : between(1, 34);
  return `${has_sign && random() < 0.5 ? "-" : ""}${digits(length)}e${between(low, high) - length + 1}`;
}

function near_one() {
  const length = between(1, 33);
  const gap = BigInt(digits(between(1, Math.max(1, length - 1))));
  return `${ten(length) + (random() < 0.5 ? -gap : gap)}e-${length}`;
}

function angle() {
  if (random() < 0.4) {
    const length = between(5, 34);
    const text = ((PI * BigInt(between(1, random() < 0.5 ? 20 : 1e9))) / 2n).toString();
    return `${random() < 0.5 ? "-" : ""}${text.slice(0, length)}e${text.length - 150 - length}`;
  }
  return random() < 0.3 ? number(-60, -3) : random() < 0.3 ? number(2, 48) : number(-3, 2);
}

function in_degrees() {
  if (random() < 0.4) {
    const length = between(1, 30);
    return `${BigInt(between(-40, 40) * 90) * ten(length) + BigInt(between(-9, 9))}e-${length}`;
  }
  return random() < 0.3 ? number(-60, -3) : random() < 0.3 ? number(2, 200) : number(-3, 2);
}

function sides_of(text, is_radians) {
  const [above, below] = read(text);
  if (is_radians) return sine_and_cosine((above * UNIT) / below);
  return sine_and_cosine(((above % (360n * below)) * PI) / (180n * below));
}

function arc_of(high, wide, is_radians) {
  const is_steep = size(high) > size(wide);
  const ratio = is_steep ? [size(wide), size(high)] : [size(high), size(wide)];
  let out = arc((ratio[0] * UNIT) / ratio[1]);
  if (is_steep) out = PI / 2n - out;
  if (wide < 0n) out = PI - out;
  if (high < 0n) out = -out;
  out = without_noise(out);
  return is_radians ? [out, UNIT] : [out * 180n, PI];
}

function arc_from_side(text, is_cosine, is_radians) {
  const [above, below] = read(text);
  const other = root((below * below - above * above) * UNIT * UNIT);
  const own = above * UNIT;
  return is_cosine ? arc_of(other, own, is_radians) : arc_of(own, other, is_radians);
}

const KINDS = {
  exponential: { inputs: () => [random() < 0.3 ? number(-40, -1) : number(-1, 2)], run: (x) => exponential(read(x)) },
  logarithm: { inputs: () => [random() < 0.4 ? near_one() : number(-300, 300, false)], run: (x) => logarithm(read(x)) },
  logarithm_to: {
    inputs: () => [number(-30, 30, false), random() < 0.5 ? `${between(2, 16)}e0` : number(-3, 5, false)],
    run: (x, base) => {
      const [first, second] = [logarithm(read(x)), logarithm(read(base))];
      return [first[0] * second[1], first[1] * second[0]];
    },
  },
  fraction_power: {
    inputs: () => [random() < 0.2 ? near_one() : number(-9, 12, false), number(-6, 0)],
    run: (x, y) => {
      const [growth, power] = [logarithm(read(x)), read(y)];
      return exponential([growth[0] * power[0], growth[1] * power[1]]);
    },
  },
  geometric_mean: {
    inputs: () => [number(-30, 30, false), number(-3, 3, false), number(-90, 100, false)],
    run: (...list) => exponential([list.reduce((sum, text) => sum + plain_logarithm(...read(text)), 0n), 3n * UNIT]),
  },
};
for (const is_radians of [false, true]) {
  const unit = is_radians ? "_radians" : "_degrees";
  const inputs = () => [is_radians ? angle() : in_degrees()];
  const side = () => [random() < 0.3 ? near_one() : number(-30, -1)];
  KINDS["sine" + unit] = { inputs, run: (x) => [sides_of(x, is_radians)[0], UNIT] };
  KINDS["cosine" + unit] = { inputs, run: (x) => [sides_of(x, is_radians)[1], UNIT] };
  KINDS["tangent" + unit] = { inputs, run: (x) => sides_of(x, is_radians) };
  KINDS["arc_sine" + unit] = { inputs: side, run: (x) => arc_from_side(x, false, is_radians) };
  KINDS["arc_cosine" + unit] = { inputs: side, run: (x) => arc_from_side(x, true, is_radians) };
  KINDS["arc_tangent" + unit] = {
    inputs: () => [number(-20, 20), number(-20, 20)],
    run: (y, x) => {
      const [high, wide] = [read(y), read(x)];
      return arc_of(high[0] * wide[1], wide[0] * high[1], is_radians);
    },
  };
}

function rounded([above, below]) {
  if (below < 0n) [above, below] = [-above, -below];
  if (above === 0n) return "0";
  const large = size(above);
  let power = large.toString().length - below.toString().length;
  if (power >= 0 ? large < below * ten(power) : large * ten(-power) < below) power--;
  const shift = 33 - power;
  const top = shift >= 0 ? large * ten(shift) : large;
  const bottom = shift >= 0 ? below : below * ten(-shift);
  const text = ((top * 2n + bottom) / (bottom * 2n)).toString();
  const short = text.replace(/0+$/, "");
  return `${above < 0n ? "-" : ""}${short}e${text.length - short.length - shift}`;
}

const lines = [];
for (const [name, { inputs, run }] of Object.entries(KINDS)) {
  for (let found = 0; found < count; ) {
    const given = inputs();
    const [above, below] = read(given[0]);
    if (name.startsWith("arc_") && !name.startsWith("arc_tangent") && size(above) >= below) continue;
    if (name === "exponential" && size(above) > 700n * below) continue;
    if (name === "fraction_power" && Number(given[1].split("e")[1]) >= 0) continue;
    const out = run(...given);
    if (out[1] === 0n) continue;
    lines.push([name, given.join(" "), rounded(out)].join("\t"));
    found++;
  }
}
process.stdout.write(lines.join("\n") + "\n");
