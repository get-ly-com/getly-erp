# Industry screen score (MASTERPIECE 7-area rubric)

Scored by `scripts/score-screens.mjs` on 2026-11-25.

- Screens scored: **17,190**
- Average score: **4.80 / 5**
- At 5 in every area (ship bar): **4,567 (26.6%)**
- Lowest area per screen: 5 → 4,567, 4 → 9,830, 3 → 2,793, 2 → 0, 1 → 0

## By area

| Area | Avg | at 5 | at 4 | at 3 or less |
|---|---:|---:|---:|---:|
| Accessibility | 5.00 | 100.0% | 0.0% | 0.0% |
| Interaction & feedback | 5.00 | 100.0% | 0.0% | 0.0% |
| Layout & responsive | 5.00 | 100.0% | 0.0% | 0.0% |
| Visual hierarchy | 4.86 | 85.7% | 14.3% | 0.0% |
| Charts & data | 4.64 | 70.7% | 22.3% | 7.0% |
| Filtering & navigation | 4.83 | 82.9% | 17.1% | 0.0% |
| Decision support | 4.27 | 37.8% | 51.7% | 10.5% |

## What costs points

| Reason | Screens |
|---|---:|
| Decision support: only one "needs attention" tile | 8,881 |
| Charts & data: chart has no hover/keyboard readout | 3,835 |
| Filtering & navigation: nothing to group or filter by beyond status | 2,945 |
| Visual hierarchy: summary tile that always shows — | 2,348 |
| Decision support: no live "needs attention" tile | 1,804 |
| Charts & data: matrix view falls back (missing data) | 469 |
| Charts & data: roster view falls back (missing data) | 345 |
| Charts & data: gauge view falls back (missing data) | 323 |
| Visual hierarchy: headline is a date field | 99 |
| Charts & data: agenda view falls back (missing data) | 50 |
| Charts & data: calendar view falls back (missing data) | 8 |
| Visual hierarchy: headline is a number field | 8 |
| Visual hierarchy: headline is a datetime field | 4 |
| Accessibility: two fields share a label | 4 |

## By view

| View | Screens | Avg | Ship-ready |
|---|---:|---:|---:|
| gauge | 347 | 4.50 | 0% |
| roster | 353 | 4.67 | 2% |
| chart | 3,077 | 4.70 | 0% |
| matrix | 841 | 4.74 | 39% |
| ledger | 734 | 4.75 | 0% |
| table | 3,528 | 4.77 | 7% |
| timeline | 2,824 | 4.78 | 31% |
| wallet | 1,036 | 4.85 | 10% |
| board | 806 | 4.88 | 19% |
| cards | 224 | 4.91 | 77% |
| stepper | 1,262 | 4.94 | 59% |
| agenda | 390 | 4.96 | 85% |
| calendar | 163 | 4.99 | 95% |
| checklist | 1,605 | 4.99 | 92% |

## Weakest 10 patterns

| Pattern | Screens | Avg | Ship-ready |
|---|---:|---:|---:|
| Product recall | 135 | 4.29 | 0% |
| Production run / batch (yield) | 64 | 4.43 | 0% |
| Survey / feedback | 236 | 4.57 | 0% |
| Class / session attendance | 55 | 4.57 | 0% |
| Lab test / sample results | 148 | 4.58 | 0% |
| Shift / roster | 34 | 4.58 | 0% |
| Medical / clinical assessment | 28 | 4.60 | 0% |
| Temperature / environment log (threshold band) | 58 | 4.61 | 0% |
| Incident | 1,052 | 4.62 | 0% |
| Near miss / safety observation | 21 | 4.64 | 0% |

## Lowest 20 screens

- 4.29 agriculture_1.crop_production.vegetable_farming / Vegetable withdrawals and recalls: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 agriculture_1.crop_production.fruit_farming / Fruit withdrawals and mock recalls: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 agriculture_1.crop_production.spice_farming / Spice lot rejections and mock recalls: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 agriculture_1.crop_production.seed_production / Seed lot recalls: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 agriculture_1.animal_husbandry_livestock.cattle_farming / Animal medicine and withdrawal: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 agriculture_1.animal_husbandry_livestock.chicken_farming / Medication and withdrawal: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 agriculture_1.animal_husbandry_livestock.pig_farming / Medicine and withdrawal: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 agriculture_1.animal_husbandry_livestock.animal_feed_production / Customer complaint and recall: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 agriculture_1.aquaculture_fisheries.oyster_farming / Shellfish recalls and closures: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 agriculture_1.aquaculture_fisheries.mussel_farming / Mussel recalls and biotoxin closures: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 agriculture_1.aquaculture_fisheries.seafood_processing / Product recall: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 mining_2.oil_gas.oilfield_equipment / Equipment safety alerts and recalls: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 mining_2.industrial_minerals.salt / Salt product recalls: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 manufacturing_4.food_beverage_manufacturing.meat_processing / Mock recall exercises: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 manufacturing_4.food_beverage_manufacturing.meat_processing / Meat product recalls and withdrawals: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 manufacturing_4.food_beverage_manufacturing.poultry_processing / Mock recall exercises: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 manufacturing_4.food_beverage_manufacturing.dairy_manufacturing / Mock recall exercises: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 manufacturing_4.food_beverage_manufacturing.dairy_manufacturing / Dairy product withdrawals and recalls: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 manufacturing_4.food_beverage_manufacturing.cheese_production / Cheese recalls and withdrawals: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
- 4.29 manufacturing_4.food_beverage_manufacturing.milk_processing / Mock recall exercises: summary tile that always shows —; gauge view falls back (missing data); no live "needs attention" tile
