# Downloads the two EdNA (Educational Names & Addresses) extracts that
# together cover every public and private/nonpublic school PDE has ever
# registered, open or closed:
# https://www.edna.pa.gov/Screens/Extracts/wfExtractPublicSchools.aspx
# https://www.edna.pa.gov/Screens/Extracts/wfPNP.aspx
#
# Both extract pages are classic ASP.NET WebForms: submitting the "Export"
# button does a POST back to the same URL carrying the page's __VIEWSTATE/
# __EVENTVALIDATION tokens (obtained from an initial GET) plus the selected
# filter checkboxes, and the response is the export file itself. Both
# Status filter checkboxes (Open and Closed) and every category checkbox
# are selected here, county/IU are left at "ALL", so each export is the
# complete statewide roster.

library(httr)
library(stringr)

extract_hidden <- function(html, id) {
  m <- str_match(html, paste0('id="', id, '" value="([^"]*)"'))
  if (is.na(m[, 2])) "" else m[, 2]
}

edna_export <- function(url, status_body, dest_path) {
  h <- handle(url)
  r1 <- GET(url, handle = h, user_agent("Mozilla/5.0"))
  html <- content(r1, as = "text", encoding = "UTF-8")

  body <- c(
    list(
      "__EVENTTARGET" = "",
      "__EVENTARGUMENT" = "",
      "__VIEWSTATE" = extract_hidden(html, "__VIEWSTATE"),
      "__VIEWSTATEGENERATOR" = extract_hidden(html, "__VIEWSTATEGENERATOR"),
      "__EVENTVALIDATION" = extract_hidden(html, "__EVENTVALIDATION"),
      "ctl00$MainContent$RadStyleSheetManager1_TSSM" = "",
      "ctl00$MainContent$RadScriptManager1_TSM" = "",
      # both Status checkboxes: 1 = Open, 2 = Closed
      "ctl00$MainContent$chkStatusList$0" = "1",
      "ctl00$MainContent$chkStatusList$1" = "2",
      "ctl00$MainContent$ddlCountyList" = "-1",
      "ctl00$MainContent$ddlIU" = "-1",
      "ctl00$MainContent$cmdExport" = "Export"
    ),
    status_body
  )

  r2 <- POST(url, handle = h, body = body, encode = "form", user_agent("Mozilla/5.0"))
  stop_for_status(r2)
  content_type <- headers(r2)$`content-type`
  if (!str_detect(content_type, "spreadsheetml")) {
    stop("Expected an .xlsx export from ", url, " but got content-type: ", content_type)
  }

  writeBin(content(r2, as = "raw"), dest_path)
  message("Downloaded ", basename(dest_path))
}

dest_dir <- "data/source/edna"
dir.create(dest_dir, showWarnings = FALSE, recursive = TRUE)

edna_export(
  "https://www.edna.pa.gov/Screens/Extracts/wfExtractPublicSchools.aspx",
  list(
    "ctl00$MainContent$chkAllPublicEntities" = "on",
    "ctl00$MainContent$chkAllPublicSchools" = "on"
  ),
  file.path(dest_dir, "edna_public_schools.xlsx")
)

edna_export(
  "https://www.edna.pa.gov/Screens/Extracts/wfPNP.aspx",
  list(
    "ctl00$MainContent$chkAllCategories" = "on"
  ),
  file.path(dest_dir, "edna_private_schools.xlsx")
)
