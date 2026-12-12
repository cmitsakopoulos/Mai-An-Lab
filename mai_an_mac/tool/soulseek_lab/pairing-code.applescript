-- Local-only companion to the private iPhone preview.
on run
	set trialRoot to (POSIX path of (path to application support folder from user domain)) & "MaiAn-Companion-Lab"
	repeat
		try
			set pairingCode to do shell script "cd " & quoted form of trialRoot & " && test -s current.pid && kill -0 \"$(cat current.pid)\" && /usr/bin/awk '/Pairing PIN: [0-9][0-9][0-9][0-9]$/ { code=$NF } END { if (length(code)!=4) exit 1; print code }' current/run/companion.log"
		on error
			display dialog "Start Private iPhone Companion on this Mac, then open Soulseek Pairing Code again." with title "Mai An • Soulseek Pairing Code" buttons {"Done"} default button "Done"
			return
		end try
		set response to display dialog "Enter this four-digit code in Mai An Preview on your iPhone." & return & return & pairingCode with title "Mai An • Soulseek Pairing Code" buttons {"Refresh", "Done"} default button "Done"
		if button returned of response is "Done" then return
	end repeat
end run
