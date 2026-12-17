# Frontend (SEO)

**Applies when:** the app is a **public, indexable content site** (marketing site, docs, blog). **N/A for internal tools and pure APIs — skip and say so once.**

Ground every judgment in `path:line`. External-console registration (GSC / Bing / Rich Results / OGP validation) lives in `manual-setup.md`, not here. Which searches the pages should answer, and what to do with the results after launch, belong to the `plan-seo` skill.

Each item names a `verify:` and a `pass:`. Almost everything here is delivered as markup or a header, so the served response is the evidence — and for SEO specifically, the response that matters is the **production** one: `metadataBase`, canonical URLs, and the robots directive are exactly the values that differ between environments, which is why reading them off a local build is misleading rather than merely weaker.

## Checklist
- [ ] `metadataBase` set from the production URL (env-driven) — otherwise OG/canonical URLs resolve to the preview domain and break in prod
      `verify:` read the rendered `og:url` and `link rel=canonical` from the production response · `pass:` absolute URLs on the production origin. A preview-domain canonical served in production points search engines at the wrong host, and it is only visible in the rendered output
- [ ] Only one host is indexable: the platform's default domain (`*.pages.dev`, `*.vercel.app`, `*.workers.dev`) and preview deployments redirect to the production domain or send `X-Robots-Tag: noindex`
      `verify:` `curl -sSI` the platform hostname and a preview URL · `pass:` a redirect, an authentication wall or `noindex` on each. A canonical tag alone is a hint, not a block. Do not assume the platform handles it: some do this for previews but not for the project's own default domain. This settles indexing only: `security.md` sets a stricter bar for previews, so merge with its item
- [ ] One URL per page: internal links, canonical, sitemap and JSON-LD all use the form the server answers with 200 (trailing slash, case, `www`)
      `verify:` collect the internal `href`s from the built or served pages and request each · `pass:` none returns a 3xx. Canonical and sitemap can be right while every link goes through a redirect, so compare the links themselves. Build paths in one helper; hand-written paths drift. The `www`/apex redirect itself belongs to `delivery-infra.md`, so merge
- [ ] Per-page `title`/template and meta description on key pages; `alternates.canonical` on important pages
      `verify:` extract `<title>` and description from every page and list duplicates (run `sort`/`uniq` with `LC_ALL=C`: macOS's default locale reports false duplicates for Japanese text) · `pass:` each page distinct and descriptive — a template applied but never overridden yields the same title sitewide, which reads as configured
- [ ] `allowIndexing` actually enabled in production (no stray site-wide `noindex`); no leftover example/sample routes indexed
      `verify:` `curl -sS -D - <prod url>/` and check **both** the `X-Robots-Tag` response header and the `robots` meta tag · `pass:` neither says `noindex`. Check both: a header set at the platform layer overrides correct markup and is invisible in the HTML. This is the single highest-cost item in the bucket — a site launched with `noindex` is simply absent from search until someone notices
- [ ] `noindex` is used only where it is meant, and it can take effect: error pages, internal search, filter combinations and unfinished drafts. Duplicates get a canonical, not `noindex`
      `verify:` list every page on the production host that sends `noindex`, with the reason; compare the list with the sitemap, the canonical tags and `robots.txt` · `pass:` each has a reason someone can defend, none is in the sitemap, none has a canonical pointing to a different URL (two conflicting signals), and none is blocked by `robots.txt` (a crawler that cannot fetch the page never sees the `noindex`). **A page with little prose but facts nobody else publishes is not a page to hide**: report a rule that hides a large share of real content as a question, with the count
- [ ] Error pages return the correct status code
      `verify:` `curl -sSI` a non-existent path and read the status line · `pass:` 404 status, not a 200 soft-404 — some static hosts return the home page with 200 when the build has no `404.html`. Cross-check with `frontend-web.md`'s 404 item and merge the finding
- [ ] The main content is in the HTML the server sends
      `verify:` `curl` a key page and look for its main text, links and headings · `pass:` they are present without JavaScript. Google renders JavaScript, but many other crawlers and link-preview bots do not. Same evidence as `aio-llmo.md`'s text item, so merge
- [ ] Multiple languages: each has its own URL, and `hreflang` is complete
      `verify:` fetch each language's page and read `<html lang>`, canonical and the `alternate` links · `pass:` each page's canonical is itself, every version lists all versions including itself, URLs are absolute, and the links are mutual — Google ignores a pair that does not point both ways. Switching language in place, on one URL, leaves only one language to find
- [ ] `openGraph` + `twitter` metadata (og:title/description/url/image, twitter:card); OG image (1200×630)
      `verify:` read the tags from the response, then `curl -sSI` the `og:image` URL · `pass:` all tags present and the image URL returns 200 with the right dimensions. A relative or preview-domain `og:image` is the usual break, and every social platform silently drops it
- [ ] The preferred preview image is named, and is about the page
      `verify:` read `og:image` and JSON-LD `primaryImageOfPage` (or `image` on the main entity) · `pass:` where more than one is set, they agree. Google chooses the image automatically, and both are documented ways to influence it. It advises against a generic image such as the logo; a site may still choose that, for example when it has no right to redistribute the page's images — then record the reason
- [ ] `max-image-preview:large` in the `robots` directive (production only), so that Google may show a large image preview
      `verify:` read the robots directive from the production response · `pass:` present in production
- [ ] `robots.txt` (allow public, disallow `/api` and monitoring/tunnel routes, declare sitemap) and a sitemap that includes dynamically generated pages
      `verify:` `curl <url>/robots.txt` and `curl <url>/sitemap.xml` · `pass:` both return content rather than 404, `/api` and any monitoring or tunnel route are disallowed, the sitemap is declared in robots.txt, and its URL count matches the number of **indexable** pages, not of built pages. A sitemap listing only static routes is the standard omission. `<lastmod>`, if present, is the date the content really changed; leave it out rather than writing the build date, because Google uses it only when it is consistently accurate. `priority` and `changefreq` are ignored
- [ ] Structured data (JSON-LD) matches what the page shows: `Organization` / `WebSite` on the home page, `BreadcrumbList`, and the type that fits the content
      `verify:` extract the JSON-LD from the served HTML, confirm it parses, and check its claims against the visible page · `pass:` valid and factual, and the thing it describes and every claim about it are visible on the page. Identifiers such as `sameAs` and `@id` are not judged by this (our reading; Google's rule names no exception). It needs **no CSP nonce**: a JSON-LD block is data, and the HTML standard returns before the CSP check for it. Do not add `FAQPage` or `HowTo` to win a rich result: Google stopped showing both (FAQ on 2026-05-07). Console-side validation via the Rich Results Test belongs to `manual-setup.md`
- [ ] Outbound links are labelled for what they are
      `verify:` list external links with their `rel`, and ask the owner which are paid or affiliate links · `pass:` those carry `sponsored` (preferred) or `nofollow`. Advice, not a Gap: links cited as sources need no `nofollow`
- [ ] Single H1, semantic heading order, meaningful `alt` (decorative images `alt=""`)
      `verify:` extract the heading outline and image alt attributes from the rendered page · `pass:` one H1, no skipped level — same evidence as `frontend-a11y.md`'s heading item, so merge rather than reporting twice

## Best-practice sources (fetch the live page; it wins over this file — SEO behavior is fast-moving)
- What changed recently, read this first — https://developers.google.com/search/updates
- Google Search Essentials — https://developers.google.com/search/docs/essentials
- Structured data — https://developers.google.com/search/docs/appearance/structured-data
- robots meta / preview controls (`max-image-preview` etc.) — https://developers.google.com/search/docs/crawling-indexing/robots-meta-tag
- `noindex` — https://developers.google.com/search/docs/crawling-indexing/block-indexing
- Canonical URLs — https://developers.google.com/search/docs/crawling-indexing/consolidate-duplicate-urls
- Sitemaps — https://developers.google.com/search/docs/crawling-indexing/sitemaps/build-sitemap
- Languages — https://developers.google.com/search/docs/specialty/international/localized-versions
- Outbound links — https://developers.google.com/search/docs/crawling-indexing/qualify-outbound-links
- Preferred image — https://developers.google.com/search/docs/appearance/google-images
- Why JSON-LD is not subject to CSP ("prepare the script element") — https://html.spec.whatwg.org/multipage/scripting.html
