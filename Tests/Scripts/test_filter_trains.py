import csv
import io
import os
import subprocess
import sys
import tempfile
import unittest
import zipfile

SCRIPT = os.path.join(os.path.dirname(__file__), "../../Scripts/filter-trains.py")
FEED = {
    "agency": "agency_id,agency_name,agency_url,agency_timezone\nA,Rail,https://rail.de,Europe/Berlin",
    "routes": "route_id,agency_id,route_short_name,route_type\nICE,A,ICE,101\nRE,A,RE,2\nS,A,S,109\nBUS,A,1,700\nTRAM,A,2,0\nMETRO,A,U1,401",
    "trips": "route_id,service_id,trip_id,trip_short_name\n"
    + "\n".join(f"{r},{s},{r}-{s},000287" for r in ("ICE", "RE", "S", "BUS", "TRAM", "METRO") for s in ("DAILY", "OLD")),
    "stop_times": "trip_id,arrival_time,departure_time,stop_id,stop_sequence\n"
    + "\n".join(f"{r}-DAILY,08:00:00,08:00:00,{r}-stop,1" for r in ("ICE", "RE", "S", "BUS", "TRAM", "METRO")),
    "stops": "stop_id,stop_name,parent_station\nICE-stop,Platform 1,HBF\nRE-stop,Platform 2,\nS-stop,Platform 3,\nBUS-stop,Street,\nTRAM-stop,Square,\nMETRO-stop,Hall,\nHBF,Hauptbahnhof,",
    "calendar": "service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\n"
    "DAILY,1,1,1,1,1,1,1,20260101,20271231\nOLD,1,1,1,1,1,1,1,20260101,20260131",
    "calendar_dates": "service_id,date,exception_type\nDAILY,20270110,2\nDAILY,20271001,2",
}


class FilterTrains(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.input, self.output = (os.path.join(folder.name, name) for name in ("all.zip", "trains.zip"))
        self.write(FEED)

    def write(self, feed):
        with zipfile.ZipFile(self.input, "w") as archive:
            for name, content in feed.items():
                archive.writestr(name + ".txt", "\ufeff" + content)

    def run_script(self, *options):
        command = [sys.executable, SCRIPT, self.input, self.output, "--today", "2027-01-05", "--days", "30", *options]
        return subprocess.run(command, capture_output=True, text=True)

    def column(self, file, name):
        with zipfile.ZipFile(self.output) as archive:
            return [row[name] for row in csv.DictReader(io.TextIOWrapper(archive.open(file + ".txt"), "utf-8"))]

    def test_keeps_trains_only(self):
        self.assertEqual(self.run_script().returncode, 0)
        self.assertEqual(self.column("routes", "route_id"), ["ICE", "RE", "S"])
        self.assertEqual(self.column("trips", "trip_id"), ["ICE-DAILY", "RE-DAILY", "S-DAILY"])
        self.assertEqual(self.column("stop_times", "trip_id"), ["ICE-DAILY", "RE-DAILY", "S-DAILY"])

    def test_keeps_the_stops_of_trains_and_their_stations(self):
        self.run_script()
        self.assertEqual(self.column("stops", "stop_id"), ["ICE-stop", "RE-stop", "S-stop", "HBF"])

    def test_ends_the_calendars_with_the_period(self):
        self.run_script()
        self.assertEqual(self.column("calendar", "start_date"), ["20270104"])
        self.assertEqual(self.column("calendar", "end_date"), ["20270203"])
        self.assertEqual(self.column("calendar_dates", "date"), ["20270110"])

    def test_train_numbers(self):
        self.run_script()
        self.assertEqual(set(self.column("trips", "trip_short_name")), {"000287"})
        self.run_script("--strip-zeros")
        self.assertEqual(set(self.column("trips", "trip_short_name")), {"287"})

    def test_keeps_the_previous_file_when_the_new_one_has_no_train(self):
        self.run_script()
        with open(self.output, "rb") as file:
            previous = file.read()
        self.write({**FEED, "routes": "route_id,agency_id,route_short_name,route_type\nBUS,A,1,700"})
        self.assertNotEqual(self.run_script().returncode, 0)
        with open(self.output, "rb") as file:
            self.assertEqual(file.read(), previous)


if __name__ == "__main__":
    unittest.main()
