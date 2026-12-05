# Brath

## Свободное место у выреза

Живой замер 03.12.2026 на MacBook владельца (macOS 27, встроенный экран 1728×1117, вырез 185×32
точки по X 771,5…956,5). Пробовали публичные источники без новых разрешений:

| Источник | Что вернул |
|---|---|
| `CGWindowListCopyWindowInfo` | Полосу выреза пересекают два окна: фон рабочего стола (слой 20) и строка меню целиком (слой 24, 1728×33). Отдельных окон значков (слой 25) и меню программ нет, даже при уже выданной «Записи экрана» |
| `NSStatusItem` и окна уровня `.statusBar` | Только свои значки; чужие недоступны |
| `auxiliaryTopLeftArea` / `auxiliaryTopRightArea`, `visibleFrame`, `NSStatusBar.thickness` | Геометрия экрана и выреза, но не занятость строки меню |

Accessibility дал бы позиции меню и значков, но требует права «Универсальный доступ», а с App
Sandbox, в которой работает Brath, межпроцессный Accessibility несовместим.

Вывод: на macOS 27 занятое место в строке меню без нового разрешения не узнать. Решение владельца
03.12 — Brath выглядывает: в покое виден только вырез, крыло появляется на время выглядывания и
событий (спецификация, раздел «Устройство»).

## Живая шторка (04.12.2026)

Решение 04.12 заменяет описанное выше выглядывание: Brath сидит справа почти постоянно. Чистая
функция `BrathRoutine.scene(elapsed:reduceMotion:from:)` задаёт кадр, положение, отражение,
ширину шторки и буквы сна. `BrathDirector` использует переданные часы и случайный источник.
Окно фиксировано: от правой границы выреза −64 до +92, высотой с вырез. Чёрная форма начинается
внутри выреза, а спрайт и буквы ограничены её общей анимированной маской. Наведение оставляет
клики доступными значкам под шторкой. На внешнем экране остаётся только кадр в строке меню.

Для показа принимается уведомление `local.pult.brath.tour`; Хомяк его не отправляет. Показ
проходит все сценарии, включая шесть секунд сна, затем возвращается к обычному расписанию.
Наведение прерывает показ. При уменьшении движения нет перемещений, прыжков и норки;
наведение мгновенно скрывает спрайт, во сне остаётся одна неподвижная z.

Лист кадров, формы и сценариев:
`swift run --disable-sandbox --cache-path .build/cache HomyakChecks --brath-sheet .build/brath-sheet.png`.
Лист моделирует непрозрачный физический вырез; в раскадровке показан срез у его правой стороны.
Живой показ, замер CPU <1 % и энергопотребления выполняются на MacBook владельца до выпуска.

## Заимствования

[DynamicNotchKit](https://github.com/MrKai77/DynamicNotchKit/blob/cd0b3e52d537db115ad3a9d89601f20e0bee8d27/Sources/DynamicNotchKit/Views/NotchShape.swift)
(MIT, © 2025 Kai Azim): числа 6/14 и построение компактной формы квадратичными кривыми.
Левая граница адаптирована: она спрятана внутри выреза. Код boring.notch не использовался.

[oneko.js](https://github.com/adryd325/oneko.js) (MIT, © adryd): идея ритма случайных действий
в среднем раз в ~20 секунд. Алгоритм расписания написан самостоятельно.
Shimeji: только диапазон длительности покоя 20–60 секунд. Код и рисунки не заимствовались.
Все рисунки Brath, новые кадры и пиксельные глифы — свои. Легенда строк новых кадров:
`.` прозрачный, `o` контур, `b` коричневый, `t` шерсть, `h` блик, `c` кремовый,
`e` тёмный глаз, `w` белый тёплый, `p` розовый, `f` лапы, `s` светлый #F4F6F8.

Текст лицензии DynamicNotchKit:

```text
MIT License

Copyright (c) 2025 Kai Azim

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
