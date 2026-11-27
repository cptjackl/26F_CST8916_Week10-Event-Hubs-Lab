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

SELECT
    System.Timestamp() AS WindowEndUtc,
    COUNT(*) AS EventCount
INTO 
    [spike-alerts]
FROM 
    [clickstream-requests] TIMESTAMP BY [timestamp]
GROUP BY   
    TumblingWindow(second, 10)
HAVING COUNT(*) > 3