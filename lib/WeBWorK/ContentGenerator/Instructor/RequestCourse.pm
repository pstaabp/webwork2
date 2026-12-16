package WeBWorK::ContentGenerator::Instructor::RequestCourse;
use Mojo::Base 'WeBWorK::ContentGenerator', -signatures;

=head1 NAME

WeBWorK::ContentGenerator::Instructor::RequestCourse - display a course request form.

=cut

use Fcntl qw(LOCK_EX LOCK_SH O_CREAT O_RDONLY O_RDWR SEEK_SET);
use DateTime;
use POSIX qw(strftime);
use Text::CSV;
use YAML::XS qw(Dump Load);

sub pre_header_initialize ($c) {
	my $sourceCourseIDs = $c->sourceCourseIDsForUser;
	$c->stash->{sourceCourseIDs} = $sourceCourseIDs;

	if ($c->req->method eq 'POST') {
		if (defined $c->param('edit_request')) {
			$c->editCourseRequest($c->param('edit_request'));
		} elsif (defined $c->param('delete_request')) {
			$c->deleteCourseRequest($c->param('delete_request'));
		} elsif (defined $c->param('update_request')) {
			if (defined $c->param('request_index')) {
				$c->processCourseRequest($sourceCourseIDs, $c->param('request_index'));
			} else {
				$c->addbadmessage($c->maketext('The selected course request could not be found.'));
			}
		} else {
			$c->processCourseRequest($sourceCourseIDs);
		}
	}

	my $current_user = $c->param('user');
	my $all_course_requests = $c->loadCourseRequests;
	my @course_requests;
	for my $index (0 .. $#$all_course_requests) {
		my $request = $all_course_requests->[$index];
		next unless ($request->{user_id} // '') eq $current_user;
		push @course_requests, { index => $index, request => $request };
	}
	$c->stash->{courseRequests} = \@course_requests;

	return;
}

sub initialize ($c) {
	my $status_message = $c->authen->flash('status_message') || '';
	$c->addgoodmessage($status_message) if length $status_message;

	return;
}

sub sourceCourseIDsForUser ($c) {
	my $ce = $c->ce;

	my $faculty_file = "$ce->{courseDirs}{templates}/faculty.csv";
	open my $faculty_fh, '<:encoding(UTF-8)', $faculty_file
		or die "Unable to open faculty course list '$faculty_file': $!\n";

	my $csv = Text::CSV->new({ binary => 1, auto_diag => 1 })
		or die "Unable to read faculty course list '$faculty_file': " . Text::CSV->error_diag();

	my $header = $csv->getline($faculty_fh)
		or die "Faculty course list '$faculty_file' is missing its CSV header.\n";
	my %columns = map { $header->[$_] => $_ } 0 .. $#$header;

	for my $required_column (qw/course_id professor_login/) {
		die "Faculty course list '$faculty_file' is missing the '$required_column' column.\n"
			unless exists $columns{$required_column};
	}

	my $current_user = $c->param('user');
	die 'The current user is not defined while loading the faculty course list.'
		unless defined $current_user && length $current_user;

	my $last_required_column = $columns{course_id} > $columns{professor_login}
		? $columns{course_id}
		: $columns{professor_login};
	my %source_course_ids;
	while (my $row = $csv->getline($faculty_fh)) {
		die "Malformed row in faculty course list '$faculty_file'.\n" if @$row <= $last_required_column;

		my $professor_login = $row->[ $columns{professor_login} ];
		next unless defined $professor_login && $professor_login eq $current_user;

		my $course_id = $row->[ $columns{course_id} ];
		die "Faculty course list '$faculty_file' has an empty course_id for '$current_user'.\n"
			unless defined $course_id && length $course_id;
		$source_course_ids{$course_id} = 1;
	}

	die "Unable to read faculty course list '$faculty_file': " . $csv->error_diag() . "\n" unless $csv->eof;
	close $faculty_fh or die "Unable to close faculty course list '$faculty_file': $!\n";

	return [ sort { lc($a) cmp lc($b) } keys %source_course_ids ];
}

sub loadCourseRequests ($c) {
	my $request_file = $c->ce->{courseDirs}{templates} . '/course_requests.yml';
	return [] unless -e $request_file;

	sysopen my $request_fh, $request_file, O_RDONLY
		or die "Unable to open course request file '$request_file': $!\n";
	binmode $request_fh, ':encoding(UTF-8)'
		or die "Unable to set encoding for course request file '$request_file': $!\n";
	flock($request_fh, LOCK_SH) or die "Unable to lock course request file '$request_file': $!\n";

	my $existing_yaml;
	{
		local $! = 0;
		$existing_yaml = do { local $/; <$request_fh> };
		die "Unable to read course request file '$request_file': $!\n" if !defined($existing_yaml) && $!;
	}
	close $request_fh or die "Unable to close course request file '$request_file': $!\n";

	return $c->parseCourseRequests($existing_yaml // '', $request_file);
}

sub parseCourseRequests ($c, $existing_yaml, $request_file) {
	my @requests;
	if ($existing_yaml =~ /\S/) {
		for my $document (Load($existing_yaml)) {
			if (ref($document) eq 'ARRAY') {
				push @requests, @$document;
			} elsif (ref($document) eq 'HASH') {
				push @requests, $document;
			} else {
				die "Unexpected YAML document in course request file '$request_file'.\n";
			}
		}
	}

	die "Invalid request entry in course request file '$request_file'.\n"
		if grep { ref($_) ne 'HASH' } @requests;

	return \@requests;
}

sub isOwnedCourseRequest ($c, $requests, $index) {
	return 0 unless defined($index) && $index =~ /\A\d+\z/ && $index < @$requests;

	return ($requests->[$index]{user_id} // '') eq ($c->param('user') // '');
}

sub editCourseRequest ($c, $index) {
	my $requests = $c->loadCourseRequests;
	unless ($c->isOwnedCourseRequest($requests, $index)) {
		$c->addbadmessage($c->maketext('The selected course request could not be found.'));
		return;
	}

	$c->stash->{editingRequest} = {
		index   => 0 + $index,
		request => { %{ $requests->[$index] } }
	};

	return;
}

sub deleteCourseRequest ($c, $index) {
	unless ($c->modifyCourseRequests('delete', $index)) {
		$c->addbadmessage($c->maketext('The selected course request could not be found.'));
		return;
	}

	$c->authen->flash(status_message => $c->maketext('Your course request was deleted.'));
	$c->reply_with_redirect($c->systemLink($c->url_for('instructor_request_course')));

	return;
}

sub modifyCourseRequests ($c, $action, $index, $request = undef) {
	my $request_file = $c->ce->{courseDirs}{templates} . '/course_requests.yml';
	sysopen my $request_fh, $request_file, O_RDWR | O_CREAT, 0600
		or die "Unable to open course request file '$request_file': $!\n";
	binmode $request_fh, ':encoding(UTF-8)'
		or die "Unable to set encoding for course request file '$request_file': $!\n";
	flock($request_fh, LOCK_EX) or die "Unable to lock course request file '$request_file': $!\n";

	my $existing_yaml;
	{
		local $! = 0;
		$existing_yaml = do { local $/; <$request_fh> };
		die "Unable to read course request file '$request_file': $!\n" if !defined($existing_yaml) && $!;
	}
	$existing_yaml //= '';

	my $requests = $c->parseCourseRequests($existing_yaml, $request_file);
	if ($action eq 'append') {
		die "Missing course request data for append.\n" unless ref($request) eq 'HASH';
		push @$requests, $request;
	} else {
		unless ($c->isOwnedCourseRequest($requests, $index)) {
			close $request_fh or die "Unable to close course request file '$request_file': $!\n";
			return 0;
		}

		if ($action eq 'update') {
			die "Missing course request data for update.\n" unless ref($request) eq 'HASH';
			$request->{user_id}      = $requests->[$index]{user_id};
			$request->{submitted_at} = $requests->[$index]{submitted_at};
			$requests->[$index]      = $request;
		} elsif ($action eq 'delete') {
			splice @$requests, $index, 1;
		} else {
			die "Unknown course request operation '$action'.\n";
		}
	}

	seek($request_fh, 0, SEEK_SET) or die "Unable to seek in course request file '$request_file': $!\n";
	truncate($request_fh, 0) or die "Unable to clear course request file '$request_file': $!\n";
	print {$request_fh} Dump($requests)
		or die "Unable to write course request file '$request_file': $!\n";
	close $request_fh or die "Unable to close course request file '$request_file': $!\n";

	return 1;
}

sub formatCourseRequestDateTime ($c, $submitted_at) {
	return '' unless defined $submitted_at;

	my ($year, $month, $day, $hour, $minute, $second) =
		$submitted_at =~ /\A(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})Z\z/;
	return $submitted_at unless defined $year;

	my $epoch = DateTime->new(
		year      => $year,
		month     => $month,
		day       => $day,
		hour      => $hour,
		minute    => $minute,
		second    => $second,
		time_zone => 'UTC'
	)->epoch;

	my $formatted = $c->formatDateTime($epoch, '%m/%d/%Y at %I:%M %p');
	$formatted =~ s/(am|pm)\z/lc($1)/ei;

	return $formatted;
}

sub processCourseRequest ($c, $sourceCourseIDs, $requestIndex = undef) {
	my $department       = $c->param('department')       // '';
	my $course_number    = $c->param('course_number')    // '';
	my $section_number   = $c->param('section_number')   // '';
	my $copy_from_course = $c->param('copy_from_course') // '';
	my $current_user     = $c->param('user');

	s/\A\s+|\s+\z//g for ($course_number, $section_number);

	my $existing_request;
	if (defined $requestIndex) {
		my $requests = $c->loadCourseRequests;
		unless ($c->isOwnedCourseRequest($requests, $requestIndex)) {
			$c->addbadmessage($c->maketext('The selected course request could not be found.'));
			return;
		}
		$existing_request = $requests->[$requestIndex];
		$c->stash->{editingRequest} = {
			index   => 0 + $requestIndex,
			request => {
				%$existing_request,
				department       => $department,
				course_number    => $course_number,
				section_number   => $section_number,
				copy_from_course => $copy_from_course
			}
		};
	}

	my %available_source_courses = map { $_ => 1 } @$sourceCourseIDs;
	unless (
		$department =~ /\A(?:Chem|Math|Phys)\z/
		&& length($course_number)
		&& length($section_number)
		&& defined($current_user)
		&& length($current_user)
		&& ($copy_from_course eq 'none' || $available_source_courses{$copy_from_course})
	) {
		$c->addbadmessage($c->maketext('Please complete all fields and select a valid course-copy option.'));
		return;
	}

	my %request = (
		user_id          => $current_user,
		department       => $department,
		course_number    => $course_number,
		section_number   => $section_number,
		copy_from_course => $copy_from_course
	);
	my $action = defined($requestIndex) ? 'update' : 'append';
	$request{submitted_at} = strftime('%Y-%m-%dT%H:%M:%SZ', gmtime) unless defined $requestIndex;
	unless ($c->modifyCourseRequests($action, $requestIndex, \%request)) {
		$c->addbadmessage($c->maketext('The selected course request could not be found.'));
		return;
	}

	my $message = defined($requestIndex)
		? 'Your course request was updated.'
		: 'Your course request was saved.';
	$c->authen->flash(status_message => $c->maketext($message));
	$c->reply_with_redirect($c->systemLink($c->url_for('instructor_request_course')));

	return;
}

1;
