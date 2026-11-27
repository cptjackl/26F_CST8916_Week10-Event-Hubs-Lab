# CST8916 Assignment 2: Clickstream Analytics

**CST8916 — Remote Data and Real-time Applications**  
**Author: Jack Loder**

This project demonstrates a browser action travelling through Azure Event Hubs to a recent-event feed and two Azure Stream Analytics views. The browser sends events to Flask; Flask publishes them to Event Hubs. One consumer maintains the live dashboard feed, while Stream Analytics creates time-window summaries and click alerts.

## Architecture

```mermaid
flowchart LR
    Store["Store browser<br/>product or cart action"]
    Producer["Flask producer<br/>POST /track<br/>validate + timestamp"]
    Hub[("Event Hubs namespace<br/>[EVENT_HUB_NAMESPACE]<br/>hub: clickstream")]

    subgraph Recent["Recent-event path"]
        Consumer["Flask consumer<br/>consumer group: $Default"]
        Buffer["In-memory recent-event buffer<br/>and shopper summaries"]
        EventsAPI["Flask dashboard data source<br/>GET /api/events"]
    end

    subgraph Analytics["Stream Analytics path"]
        ASA["Stream Analytics job<br/>input alias: clickstream-requests<br/>consumer group: stream-analytics-cg"]
        Summary["Blob output alias: clickstream-results<br/>container: [BLOB_CONTAINER]<br/>path prefix: summary/"]
        Alert["Blob output alias: clickstream-alerts<br/>container: [BLOB_CONTAINER]<br/>path prefix: alerts/"]
        BlobAPI["Flask Blob readers<br/>GET /api/analytics<br/>GET /api/alerts"]
    end

    Dashboard["Dashboard browser<br/>recent events + 2 analytics views"]

    Store -->|JSON event| Producer
    Producer -->|publish| Hub
    Hub -->|receive| Consumer
    Consumer --> Buffer --> EventsAPI --> Dashboard
    Hub -->|read| ASA
    ASA -->|10-second device counts| Summary
    ASA -->|10-second click counts| Alert
    Summary --> BlobAPI
    Alert --> BlobAPI
    BlobAPI --> Dashboard
```

The dashboard does not connect directly to Event Hubs or Blob Storage. It polls Flask: `/api/events` reads the in-memory consumer buffer, while `/api/analytics` and `/api/alerts` read JSON output blobs. A successful `POST /track` confirms a publish, not a receive; the recent-event feed updates after the Event Hubs consumer receives the event.

## Processing and query design

### Enrichment and routing

The store adds `deviceType`, `browser`, and `os` to each event. Flask validates the payload and adds the authoritative UTC `timestamp` before publishing. Keeping these fields on the event avoids a separate reference-data lookup in Stream Analytics; the summary query can group directly on `deviceType`, and both analytics queries use the same event-time field.

The producer uses `user_id` as the Event Hubs partition key, keeping one shopper's events ordered within a partition. The Flask consumer uses the built-in `$Default` consumer group. Stream Analytics uses its own `stream-analytics-cg` group so it can process the full stream independently. Use an Event Hubs tier that allows both groups.

### Windows and the three clicks

Both analytics queries use a **10-second tumbling window**: fixed, non-overlapping windows that make short activity spikes easy to explain and avoid counting an event in multiple overlapping windows. Stream Analytics assigns each event using its `timestamp`.

Each of the three product clicks in the recording is one `product_click` event. If all three arrive in the same 10-second window, the click count reaches 3. The current dashboard rule is **more than 3** clicks (`COUNT(*) > 3`), so those three clicks alone do not trigger an alert; a fourth click must arrive before that window closes. If the intended recording demonstrates an alert on exactly the third click, change the query predicate to `COUNT(*) >= 3` and update the dashboard wording to “at least 3.”

The click events in the checked-in sample [shopstream-promotion.json](./shopstream-promotion.json) also illustrate why event time matters: the clicks at `09:00:08`, `09:00:09`, and `09:00:12` UTC straddle a 10-second boundary. The first two share one window; the third belongs to the next. Three clicks in total do not necessarily mean three clicks in one window.

### Stream Analytics queries

Create one Stream Analytics job with the input and two outputs below. The aliases are part of the queries and should match exactly.

**Input alias:** `clickstream-requests`  
Configure it to read JSON events from the `clickstream` Event Hub and use `timestamp` as the event-time field.

**Output alias:** `clickstream-results`  
This is the query in [analytics.sql](./analytics.sql):

```sql
SELECT
    System.Timestamp() AS WindowEnd,
    SUM(CASE WHEN deviceType = 'desktop' THEN 1 ELSE 0 END) AS DesktopCount,
    SUM(CASE WHEN deviceType = 'mobile' THEN 1 ELSE 0 END) AS MobileCount
INTO
    [clickstream-results]
FROM
    [clickstream-requests] TIMESTAMP BY [timestamp]
GROUP BY
    TumblingWindow(second, 10)
```

**Output alias:** `clickstream-alerts`

```sql
SELECT
    System.Timestamp() AS WindowEndUtc,
    COUNT(*) AS EventCount
INTO
    [clickstream-alerts]
FROM
    [clickstream-requests] TIMESTAMP BY [timestamp]
WHERE
    [event_type] = 'product_click'
GROUP BY
    TumblingWindow(second, 10)
HAVING
    COUNT(*) > 3
```

Configure both outputs as JSON in the same Blob Storage container. Use path patterns `summary/{date}/{time}` and `alerts/{date}/{time}` respectively. These output aliases are not the same as the Blob prefixes Flask reads; set the app's `SUMMARY_PREFIX` to `summary/` and `ALERT_PREFIX` to `alerts/`.

## Reproduce the demo

### 1. Create Azure resources

Create the following resources in `[RESOURCE_GROUP]` and `[REGION]`:

| Resource | Configuration |
| --- | --- |
| Event Hubs namespace | `[EVENT_HUB_NAMESPACE]`; choose a tier that supports two consumer groups |
| Event Hub | `clickstream`; two partitions and one-day retention are sufficient for this lab |
| Flask consumer group | `$Default` (the group used by the app) |
| Stream Analytics consumer group | `stream-analytics-cg` (dedicated to the job) |
| Blob Storage | Storage account `[STORAGE_ACCOUNT]` and container `[BLOB_CONTAINER]` |
| Stream Analytics job | `[STREAM_ANALYTICS_JOB_NAME]`; add the input alias and two output aliases above |
| App Service | `[APP_SERVICE_NAME]`; Linux, Python 3.12 |

Create an Event Hubs SAS policy for the Flask app with **Send** and **Listen** permissions. Give Stream Analytics a separate **Listen** policy for its input. Configure the job's Blob outputs with access to the storage account and the path patterns above. Keep all connection strings and keys private.

### 2. Configure Flask app settings

Set these names in the local environment or App Service **Settings → Environment variables → App settings**:

| Setting name | Value |
| --- | --- |
| `EVENT_HUB_CONNECTION_STR` | `[EVENT_HUB_CONNECTION_STRING]` from the app's Send/Listen SAS policy |
| `EVENT_HUB_NAME` | `clickstream` |
| `AZURE_STORAGE_CONNECTION_STRING` | `[AZURE_STORAGE_CONNECTION_STRING]` |
| `BLOB_CONTAINER` | `[BLOB_CONTAINER]` |
| `SUMMARY_PREFIX` | `summary/` |
| `ALERT_PREFIX` | `alerts/` |
| `SCM_DO_BUILD_DURING_DEPLOYMENT` | `true` for App Service dependency installation |

The three connection/resource values in brackets are placeholders: replace them with values from your Azure resources, and do not commit them. The Stream Analytics input and outputs are configured on the job itself; they are not Flask app settings.

### 3. Run locally (optional)

```bash
python -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt

export EVENT_HUB_CONNECTION_STR='[EVENT_HUB_CONNECTION_STRING]'
export EVENT_HUB_NAME='clickstream'
export AZURE_STORAGE_CONNECTION_STRING='[AZURE_STORAGE_CONNECTION_STRING]'
export BLOB_CONTAINER='[BLOB_CONTAINER]'
export SUMMARY_PREFIX='summary/'
export ALERT_PREFIX='alerts/'

flask --app app run --port 8000
```

Open `http://localhost:8000/` for the store and `http://localhost:8000/dashboard` for the dashboard. The Flask process starts the Event Hubs consumer when the app module loads.

### 4. Deploy to Azure App Service

1. Create the Linux Python 3.12 App Service `[APP_SERVICE_NAME]` and add the settings in the table above.
2. Keep the startup command blank for App Service's Flask/Gunicorn detection. Use one worker and one App Service instance because the recent-event buffer is in process memory.
3. This repository includes [an App Service GitHub Actions workflow](./.github/workflows/main_shopstream-app-jl.yml). Update its app name and branch for your deployment, then configure the Azure federated identity and GitHub Actions secrets referenced by that workflow. Use `[AZURE_CLIENT_ID]`, `[AZURE_TENANT_ID]`, and `[AZURE_SUBSCRIPTION_ID]` as placeholders for those values; never put credential values in this README.
4. Push to the configured branch or run the workflow manually. Wait for the GitHub Actions deployment to succeed, then open `https://[APP_SERVICE_NAME].azurewebsites.net/`.

### 5. Trigger and verify a live spike

1. Open the deployed store and dashboard in separate tabs. Use the store's product activity controls; each product-card click publishes one `product_click`.
2. To satisfy the current `COUNT(*) > 3` rule, generate **at least four product clicks within one 10-second window**. The first three clicks in the recording illustrate the count building; the fourth crosses the current threshold. Confirm that the store's activity log reports successful publishes.
3. Check the recent-event feed after the Flask consumer receives the events. It reads from `/api/events` and refreshes about every two seconds.
4. Wait for the 10-second Stream Analytics window to close, then allow for Blob output and the dashboard's 30-second analytics refresh. The summary and alert views are served by `/api/analytics` and `/api/alerts`.
5. To see desktop/mobile counts, generate events from both a desktop and a mobile browser. `deviceType` is added by the store before the event is published.

The recent-event feed and Stream Analytics views are independent paths. If an event appears in the store's publish log but not in the recent feed, check the Event Hubs consumer status. If the feed updates but an analytics view does not, check the Stream Analytics job, its aliases and output paths, and the Blob Storage settings.
