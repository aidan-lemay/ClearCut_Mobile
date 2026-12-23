/// Limits for requests to the Clearcut API.
const apiTimeout = Duration(seconds: 15);

/// A transcribe request may not return until the server has finished the work.
const transcribeTimeout = Duration(seconds: 90);

/// Call audio is small, but allow for a slow mobile connection.
const audioDownloadTimeout = Duration(seconds: 60);
