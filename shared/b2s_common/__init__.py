"""Code shared by the Python services (auth-service, core-service, capsule-runner), kept once: in the images and the
installations without container it sits beside app/ (shared/b2s_common → /app/b2s_common), imported as b2s_common.
  secret_files   passwords read from mounted files (NAME_FILE), before the settings of each service
  windows_names  the names Windows accepts for a folder, a share and a DFS folder (core and worker refuse the same)
  job_contracts  the worker contract: job types, actors and queues (core publishes, worker consumes)
  log_format     the log lines of the services: text or JSON (LOG_FORMAT), secrets masked
  version        the version of BornToShare (the tag of a release is « v » + VERSION)
"""
