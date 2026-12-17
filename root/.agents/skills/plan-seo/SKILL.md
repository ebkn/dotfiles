---
name: plan-seo
description: Plan and improve how a public site is found in search — choose the searches each page should answer, shape URLs, titles and descriptions around them, decide which pages to index, and judge changes from Search Console data. Use when starting a public site, when pages are indexed but do not rank or get no clicks, when adding many pages from data, when considering noindex, or when reading Search Console results — "SEOを整備したい", "検索に出てこない", "SEOの計画を立てたい", "Search Consoleを見て改善したい", "検索流入を増やしたい", "why doesn't this page rank", "/plan-seo". Covers strategy before launch and the measure-and-change loop after it. Not for the technical pre-launch sweep (check-production-readiness, whose SEO checklist this skill runs rather than repeats), and not for writing ads or buying links.
---

Make a site findable for the searches it can answer better than anyone else, and find out whether a change worked.

Technical SEO (status codes, canonical, sitemap, robots, structured data) lives in two checklists of the `check-production-readiness` skill, `checklists/seo.md` and `checklists/aio-llmo.md`, called **the technical checklists** below. This skill runs them and does not repeat them. Passing them makes a site **eligible** to appear; it does not make anyone choose it. In the project this skill was drawn from, few technical problems were left and the site still averaged position 26. Its pages did not say what they were for, which is consistent with that result but does not prove the cause.

## 1. Find the question the site can win

Do this before choosing URLs, and again when a page type underperforms.

1. **State the one thing this site knows that others do not publish.** If there is none, say so to the user: no markup makes up for it.
2. **List the families of searches** that lead to it, not single keywords: `<item> translation`, `<award> <year> winners`, `how to <task> with <tool>`. Use words people type, taken from Search Console, autocomplete and result pages.
3. **Search each family and read the first page of results.** Record who ranks, what form the answer takes, and what intent it serves. A family whose results all serve a different intent is not yours, even when the words match.
4. **Choose by emptiness, not only by volume.** Prefer families where nobody answers directly. A small topic with no good answer is worth more to a new site than a big one held by an encyclopedia.
5. **Write down which families you decline, and why.** Otherwise they return in every review.

Record a table: family, best current result, what we have that it lacks, the page that answers it.

## 2. Shape the pages

- [ ] **Each family has exactly one page type that answers it**
      `verify:` fill in the last column of the table · `pass:` no family without a page, and no two page types competing for one. Prefer a section on an existing page to a new set of near-empty URLs
- [ ] **The title says what the visitor gets, in their words**
      `verify:` read the title next to the family's searches · `pass:` the distinguishing words and the intent word ("list", "translation", "simulator") are both there, and come before the part that is cut off. Google sets no length limit but shortens to fit the device; about 30 full-width characters in Japanese is a working budget, not a rule
- [ ] **The title promises only what the page holds**
      `verify:` compare it with the page's actual content · `pass:` true for most of it. "List of translations" on a page where 70% have no translation sends visitors straight back
- [ ] **The description gives facts only this site has**, not a general explanation of the topic
      `verify:` cover the site name and ask whether an encyclopedia could have the same description · `pass:` it could not. For pages built from data, assemble it from fields in order of value, and drop whole clauses when it is too long, never half of one
- [ ] **What people call the thing is on the page**
      `verify:` check the original name, the common local name and older names against the visible text · `pass:` the most used name is the main one, and real variants appear once in the visible text, and may also be in JSON-LD `alternateName`. Do not list synonyms in the title or description
- [ ] **Numbers that change stay out of titles and descriptions**: search results show old ones for weeks
      `verify:` search the templates for counts and dates · `pass:` only fixed ones, such as an award year
- [ ] **The facts are right**
      `verify:` sample the claims most likely to have expired ("not yet available", "latest", prices) against a primary source · `pass:` no error, or a full recheck is scheduled. A wrong answer ranks as easily as a right one and costs the trust the site depends on
- [ ] **A test holds these rules for every page**
      `verify:` run it on the real data, not on fixtures · `pass:` unique titles and descriptions, the length budget, and the required facts are all asserted

## 3. Decide what to index

**Default: index a page that states facts someone would search for, even when it is short.** The `noindex` item in `checklists/seo.md` lists what it is for.

Before hiding a group of real pages as "thin", answer all four, and take the result to the user. It is their decision:

1. What share of the site is it, and does it include what makes the site different?
2. Is there a specific sign of harm, or only a feeling that the pages are short?
3. What will show, within the window for indexing changes in section 5, whether it was right?
4. How is it undone? Google has to crawl each page again in both directions, which can take months.

The case behind this rule: a catalogue hid 48% of its item pages because they had no summary. Over the following weeks, indexed pages fell from 538 to 486 and 28-day impressions from 133 to 58, and the hidden pages held most of the answers no other site gave. It was reversed. The numbers are small and other changes went live in the same period, so this shows the risk and does not prove the cause.

**Pages generated in bulk**: Google's scaled content abuse policy is about many pages made to manipulate rankings without helping anyone, however they are produced. Publishing verified facts as pages is fine. Filling the gaps with generated prose so that the pages look longer is the shape it describes. If generated text is shown, label it, have a person check a sample, and do not make it the reason the page exists.

## 4. Launch

1. Run the technical checklists and fix what they find. For a first public launch, run the whole `check-production-readiness` skill, which includes them.
2. Ask the user to register Search Console and Bing Webmaster Tools and submit the sitemap, on day one: data is not collected retroactively.
3. Write down the expected number of indexable pages. The sitemap count in Search Console should match that, not the number of built pages.

## 5. Measure, then change one thing

Ask for the Search Console export or screenshots; do not guess at the numbers. Record a baseline before each change: 28-day clicks, impressions, pages with impressions, indexed pages, and the reasons for pages not indexed.

| What the data shows | Look at |
| --- | --- |
| Not indexed: "page with redirect" in large numbers | Internal links that use the wrong form of the URL |
| Not indexed: "excluded by noindex" | Whether each was intended (section 3) |
| Not indexed: "crawled" or "discovered, currently not indexed" | Whether the page adds anything, and whether other pages link to it |
| Indexed, no impressions | No one searches for it, or the words are missing (sections 1 and 2) |
| Impressions, low position | Match to the intent first, then links from other sites |
| Good position, few clicks | Title and description, or the result page answers it already |
| Searches you did not expect | A family to add to the table. Often the best lead in the report |

Rules for reading it:

- **One change per measurement window**, or changes that touch different page types. Wait two to four weeks for titles and descriptions, four to eight for indexing. Three changes released on one day cannot be told apart.
- **Decide the metric and the date before releasing**, and write both down.
- **Do not judge by clicks when there are few.** Three clicks becoming zero is noise. With under a few hundred impressions, use indexed pages, impressions and which searches appear.
- **Average position gets worse when more pages start to appear.** After adding pages, that is expected.
- **Say what you cannot separate.** "Consistent with" is the strongest claim a small sample supports.

**State the ceiling.** For a new domain, age and links from other sites limit what work on the pages can do, over months. Tell the user this at the start, so that a correct page that does not rank yet is not rewritten every week.

## 6. Keep the record

Keep one SEO document in the project: the table of families, decisions with dates and reasons (the rejected ones too), baselines and results. When a later result contradicts an entry, correct the entry where it stands. Two documents that disagree are how a finished task stayed listed as the biggest opportunity.

## Auditing an existing site

When asked to review and not to change, this skill is **read and report only**. Do not edit files, run git commands that write (`git add`, `commit`, `push`), deploy, or submit anything in a search console. Some hosts run these without asking, so the absence of a prompt is not permission.

1. Run the two technical checklists, and no other bucket of `check-production-readiness`. Judge the items by "Core principle: evidence over checklist" in that skill's `SKILL.md`. Ignore notes to merge with another bucket, and put console questions to the user.
2. Apply sections 1 to 3 to the live pages.
3. Apply section 5 if the user can supply Search Console data. Without it, say that ranking and indexing were not checked.

Report findings in this order: wrong facts, pages that cannot be found, pages that do not say what they are for, then the rest.

## Limits

- The Google statements were checked on 2026-12-17. Read https://developers.google.com/search/updates before relying on one.
- The lessons come mainly from one small Japanese catalogue site with little traffic. Treat them as questions to ask, not as proven effects.

## Sources

- Titles — https://developers.google.com/search/docs/appearance/title-link
- Descriptions — https://developers.google.com/search/docs/appearance/snippet
- `noindex` — https://developers.google.com/search/docs/crawling-indexing/block-indexing
- Scaled content abuse — https://developers.google.com/search/docs/essentials/spam-policies