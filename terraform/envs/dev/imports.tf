# The four perf tables were created by hand (perf/sql/create_tables.sql) so
# the experiments could start before modules/bigquery/perf.tf merged. These
# blocks adopt them into state; without them every apply fails on
# "409 Already Exists". Safe to delete once an apply has run them.
import {
  to = module.bigquery.google_bigquery_table.raw_staging_perf
  id = "projects/${var.project_id}/datasets/${var.name_prefix}_analytics_dev/tables/raw_staging_perf"
}

import {
  to = module.bigquery.google_bigquery_table.events_landing_perf
  id = "projects/${var.project_id}/datasets/${var.name_prefix}_analytics_dev/tables/events_landing_perf"
}

import {
  to = module.bigquery.google_bigquery_table.perf_runs
  id = "projects/${var.project_id}/datasets/${var.name_prefix}_analytics_dev/tables/perf_runs"
}

import {
  to = module.bigquery.google_bigquery_table.perf_timeseries
  id = "projects/${var.project_id}/datasets/${var.name_prefix}_analytics_dev/tables/perf_timeseries"
}
