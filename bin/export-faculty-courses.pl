#!/usr/bin/env perl

=head1 NAME

export-faculty-courses.pl - export professor logins and courses to CSV.

=head1 SYNOPSIS

  export-faculty-courses.pl [options]

    Options:
      -f|--output-file FILE   CSV file to write
      -h|--help               Show this help

If no output file is specified, C<faculty-courses-TIMESTAMP.csv> is created in
the current directory.

=head1 DESCRIPTION

The script scans course permission tables in the configured WeBWorK database
and exports one row per course and professor login. A professor is a user with
an exact permission value of 10. The login is read from the matching course
user table. The configured admin course is excluded.

The CSV columns are C<course_id> and C<professor_login>.

=cut

use strict;
use warnings;

BEGIN {
	use Mojo::File qw(curfile);
	use Env        qw(WEBWORK_ROOT);

	$WEBWORK_ROOT = curfile->dirname->dirname;
}

use lib "$ENV{WEBWORK_ROOT}/lib";

use DBI;
use Getopt::Long qw(:config bundling);
use Pod::Usage;
use Text::CSV;

use WeBWorK::CourseEnvironment;

my $output_file = "faculty-courses-" . time . ".csv";
my $show_help;
GetOptions('f|output-file=s' => \$output_file, 'h|help' => \$show_help)
	or pod2usage(2);

pod2usage(0) if $show_help;

my $ce = WeBWorK::CourseEnvironment->new({ webwork_dir => $ENV{WEBWORK_ROOT} });

my $dbh = DBI->connect(
	$ce->{database_dsn},
	$ce->{database_username},
	$ce->{database_password},
	{
		PrintError => 0,
		RaiseError => 1,
	}
);
die "Unable to connect to the configured WeBWorK database.\n" unless $dbh;

my $table_names = $dbh->selectcol_arrayref('SHOW TABLES');
my %table_names = map { $_ => 1 } @$table_names;
my @course_ids;

for my $table (@$table_names) {
	next unless $table =~ /\A(.+)_permission\z/;
	my $course_id = $1;
	next if $course_id eq $ce->{admin_course_id};

	my $user_table = "${course_id}_user";
	unless ($table_names{$user_table}) {
		warn "Skipping $table because its matching user table $user_table is missing.\n";
		next;
	}

	push @course_ids, $course_id;
}

die "No non-admin course permission tables were found.\n" unless @course_ids;

my @rows;
for my $course_id (sort { lc($a) cmp lc($b) } @course_ids) {
	next if $course_id eq 'Request_New_Course';    # skip the Request_New_Course course
	my $permission_table = $dbh->quote_identifier("${course_id}_permission");
	my $user_table       = $dbh->quote_identifier("${course_id}_user");
	my $statement        = $dbh->prepare(
		"SELECT u.user_id FROM $user_table AS u "
			. "INNER JOIN $permission_table AS p ON p.user_id = u.user_id "
			. "WHERE p.permission = ? ORDER BY u.user_id"
	);
	$statement->execute(10);

	while (my ($login) = $statement->fetchrow_array) {
		push @rows, [ $course_id, $login ];
	}

	$statement->finish;
}

$dbh->disconnect;

my $csv = Text::CSV->new({ binary => 1, eol => "\n" })
	or die "Cannot use CSV: " . Text::CSV->error_diag();

open(my $out_fh, '>:encoding(UTF-8)', $output_file)
	or die "Couldn't open $output_file: $!\n";
$csv->print($out_fh, [qw(course_id professor_login)])
	or die "Couldn't write CSV header: " . $csv->error_diag() . "\n";

for my $row (@rows) {
	$csv->print($out_fh, $row)
		or die "Couldn't write CSV row: " . $csv->error_diag() . "\n";
}

close($out_fh) or die "Couldn't close $output_file: $!\n";
print "Exported " . scalar(@rows) . " professor-course rows to $output_file\n";

1;
