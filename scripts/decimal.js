const [seed, count] = process.argv.slice(2).map(Number);
let state = seed || 1;
const random = () => {
  state = (state * 48271) % 2147483647;
  return state / 2147483647;
};
const between = (low, high) => low + Math.floor(random() * (high - low + 1));
const pick = (list) => list[between(0, list.length - 1)];
const ten = (power) => 10n ** BigInt(power);
const size = (value) => (value < 0n ? -value : value);
const text = (value, power) => `${value}e${power}`;

function digits(length) {
  const kind = between(0, 5);
  const head = between(0, length);
  const digit = (index) => {
    if (kind === 0) return "9";
    if (kind === 1) return index < head ? between(0, 9) : 0;
    if (kind === 2) return index < head ? between(0, 9) : 9;
    return between(0, 9);
  };
  return Array.from({ length }, (_, index) => digit(index)).join("").replace(/^0/, "1");
}

function number(longest = 34, power = undefined) {
  const length = pick([between(1, Math.min(6, longest)), between(Math.min(28, longest), longest), between(1, longest)]);
  const value = BigInt((random() < 0.3 ? "-" : "") + digits(length));
  return { value, power: power ?? pick([-between(0, 6), -between(0, 6), between(-30, 20), between(-120, 100)]) };
}

function fraction({ value, power }) {
  return power >= 0 ? [value * ten(power), 1n] : [value, ten(-power)];
}

function without_zeros(value, power) {
  const zeros = value.toString().match(/0*$/)[0].length;
  return text(value / ten(zeros), power + zeros);
}

function rounded(above, below) {
  if (below < 0n) return rounded(-above, -below);
  if (above === 0n) return ["0", true];
  const large = size(above);
  let power = large.toString().length - below.toString().length;
  if (power >= 0 ? large < below * ten(power) : large * ten(-power) < below) power--;
  const shift = 33 - power;
  const top = shift >= 0 ? large * ten(shift) : large;
  const bottom = shift >= 0 ? below : below * ten(-shift);
  const rest = top % bottom;
  const value = top / bottom + (rest * 2n >= bottom ? 1n : 0n);
  return [(above < 0n ? "-" : "") + without_zeros(value, -shift), rest === 0n];
}

function floored(above, below) {
  if (below < 0n) return floored(-above, -below);
  return above / below - (above % below !== 0n && above < 0n ? 1n : 0n);
}

function root_of(value) {
  let guess = ten(Math.ceil(value.toString().length / 2) + 1);
  for (;;) {
    const following = (guess + value / guess) / 2n;
    if (following >= guess) return guess;
    guess = following;
  }
}

const shown = ({ value, power }) => text(value, power);

function of_two(sign) {
  const first = number();
  let second = number();
  if (random() < 0.3) second = { value: first.value + BigInt(between(-3, 3)), power: first.power };
  if (size(second.value).toString().length > 34 || second.value === 0n && "/%\\".includes(sign)) return of_two(sign);
  const [a, b] = fraction(first);
  const [c, d] = fraction(second);
  const whole = () => floored(a * d, b * c);
  const result = {
    "+": () => rounded(a * d + c * b, b * d),
    "-": () => rounded(a * d - c * b, b * d),
    "*": () => rounded(a * c, b * d),
    "/": () => rounded(a * d, b * c),
    "\\": () => rounded(whole(), 1n),
    "%": () => rounded(a * d - whole() * c * b, b * d),
    "<": () => [a * d < c * b ? "-1e0" : a * d > c * b ? "1e0" : "0", true],
  }[sign]();
  return [sign, shown(first), shown(second), ...result];
}

function of_places(mode) {
  const given = number();
  const places = random() < 0.4 ? 0 : between(-20, 20);
  let [above, below] = fraction(given);
  if (places >= 0) above *= ten(places);
  else below *= ten(-places);
  const value = {
    floor: () => floored(above, below),
    ceil: () => -floored(-above, below),
    trunc: () => above / below,
    half: () => (above < 0n ? -1n : 1n) * ((size(above) * 2n + below) / (below * 2n)),
  }[mode]();
  return [mode, shown(given), String(places), ...(places >= 0 ? rounded(value, ten(places)) : rounded(value * ten(-places), 1n))];
}

function of_root() {
  let given = number(random() < 0.5 ? 17 : 34);
  if (size(given.value).toString().length <= 17) given = { value: given.value * given.value, power: given.power * 2 };
  const value = size(given.value);
  const more = 80 + size(BigInt(given.power)).toString(2).length % 2;
  const shift = (given.power - more) % 2 === 0 ? more : more + 1;
  const large = value * ten(shift);
  const root = root_of(large);
  const is_exact = root * root === large;
  const cut = root.toString().length - 34;
  const short = (root + 5n * ten(cut - 1)) / ten(cut);
  return ["root", shown({ value, power: given.power }),
    "", without_zeros(short, (given.power - shift) / 2 + cut), is_exact && short * ten(cut) === root];
}

function of_power() {
  const given = number(random() < 0.5 ? 4 : 34, -between(0, 4));
  const times = between(-30, 60);
  const [above, below] = fraction(given).map((part) => part ** BigInt(Math.abs(times)));
  return ["power", shown(given), String(times), ...(times < 0 ? rounded(below, above) : rounded(above, below))];
}

function of_list(kind) {
  const near = between(-10, 10);
  const list = Array.from({ length: between(2, 8) }, () => (random() < 0.7 ? number(34, near + between(-3, 3)) : number()));
  if (random() < 0.3) list.push({ value: -list[0].value, power: list[0].power });
  const least = Math.min(...list.map(({ power }) => power));
  const values = list.map(({ value, power }) => value * ten(power - least));
  const sum = values.reduce((total, value) => total + value, 0n);
  const above = least >= 0 ? ten(least) : 1n;
  const below = least >= 0 ? 1n : ten(-least);
  if (kind === "sum") return [kind, list.map(shown).join(" "), "", ...rounded(sum * above, below)];
  const length = BigInt(list.length);
  const squares = values.reduce((total, value) => total + value * value, 0n);
  return [kind, list.map(shown).join(" "),
    "", ...rounded((length * squares - sum * sum) * above ** 2n, length * (length - 1n) * below ** 2n)];
}

const KINDS = [
  ...["+", "-", "*", "/", "\\", "%", "<"].map((sign) => () => of_two(sign)),
  ...["floor", "ceil", "trunc", "half"].map((mode) => () => of_places(mode)),
  of_root, of_power, () => of_list("sum"), () => of_list("variance"),
];

function is_in_range(result) {
  const [value, power] = result.replace("-", "").split("e");
  return result === "0" || Math.abs(value.length - 1 + Number(power)) < 307;
}

const lines = [];
while (lines.length < count) {
  const [kind, first, second, result, is_exact] = pick(KINDS)();
  if (is_in_range(result)) lines.push([kind, first, second, result, is_exact ? "exact" : "rounded"].join("\t"));
}
process.stdout.write(lines.join("\n") + "\n");
