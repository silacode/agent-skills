# Change outline views

Adapted from `visual-pr`'s show-me conventions. Pick at most four views. Use the smallest set that shows the shape of the change, and order them so each one builds on the last: a table or contract first, then the code that uses it. Each view is `{ caption, lang, body }`. The caption is one short sentence, and the body has at most 40 lines and no code fences.

- Use `diff` (`lang: "diff"`) when the shape already exists and the point is what changed.
- Show the whole target shape (`sql`, `ts`, `tsx`, `text`) when most of it is new.
- Keep only the calls, files, props, states, and boundaries a reviewer needs. An outline is not a file inventory.

## SQL and endpoint contracts

```sql
create table report_export_jobs (
  id uuid primary key,
  user_id uuid not null references auth.users,
  status text not null check (status in ('queued','running','done','failed','cancelled')),
  expires_at timestamptz
);
-- RLS on, no client grants: service role only
```

```text
POST /api/report-exports        { reportIds: string[] }  -> 202 { jobId }
GET  /api/report-exports                                  -> { jobs: Job[] }
GET  /api/report-exports/:id/download                     -> 302 signed URL
```

## Key data structures

```ts
type ExportJob = {
  id: string;
  status: "queued" | "running" | "done" | "failed" | "cancelled";
  progress: { done: number; total: number };
};
```

## Pseudocode or control flow

```diff
 on(export)
-  render every report in the browser
+  if estimated cost > 15s or one report > 4s
+    create background job and close the dialog
+  else
+    render in the browser
```

## Call tree

```diff
 exportReports
   buildZip
-    html2pdf(report)
+    renderReportPdf(reportDocument(report))
```

## Component tree

```diff
 <DashboardLayout>
   <Outlet />
+  <BackgroundExportsTray>     (src/features/submission-history)
+    useExportJobs()           polls while a job is queued or running
```

## Shallow file tree

```diff
 src/features/reports/pdf/
+├── reportDocument.ts      # pure field walk shared by browser and server
+├── renderReportPdf.ts     # jsPDF text renderer
-└── html2pdfExport.ts
```

## Mermaid for interaction or data flow

```mermaid
sequenceDiagram
    participant UI
    participant API as report-exports
    participant BG as report-export-background
    UI->>API: create job
    API->>BG: invoke
    BG-->>API: progress, file
    UI->>API: poll, download
```

Do not produce HTML artifacts; GitHub cannot render them in a PR body.
