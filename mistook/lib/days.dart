/// The number of a local day, as the coach counts them. It goes by the
/// calendar, so a day of 23 or 25 hours is still one day.
int dayOf(DateTime date) => DateTime.utc(date.year, date.month, date.day).difference(DateTime.utc(1970)).inDays;
