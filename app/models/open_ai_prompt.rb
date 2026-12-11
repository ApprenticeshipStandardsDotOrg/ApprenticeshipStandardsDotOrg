class OpenAIPrompt < ApplicationRecord
  DEFAULT_NAME = "Default OpenAI Prompt"
  DEFAULT_PROMPT = <<~PROMPT
    Extract registered apprenticeship occupation standard data from the following PDF text.
    Return only valid JSON. Do not include markdown, prose, code fences, or comments.

    Preserve the document's structure. Do not summarize, shorten, or collapse tables, numbered lists, bullets, skills, tasks, courses, or course topics. Copy their full source wording, including wrapped lines and nested items.
    If a section exists but labels are imperfect because of PDF text extraction, extract the best-supported values and add a short extractionWarnings entry.
    For Office of Apprenticeship state standards, Appendix A is the primary source of truth for the occupation, work process schedule, OJT approach, work process hours, competencies, and related instruction outline. Prefer Appendix A over boilerplate program language elsewhere in the document.
    First identify every distinct occupation standard or occupation-specific appendix in the document, for OA and SAA documents alike. Repeated references, alternate titles, boilerplate examples, and continuation pages do not create additional occupations.
    A changed footer/running header, reference occupation title, or course name alone is not evidence of another occupation. Require an independently headed occupation standard/work-process schedule, or a separate occupational objective with its own attributable schedule. Continuation pages can retain stale occupation names from an older template: keep those rows with the opening occupation when the schedule continues, and explain the inconsistent footer in extractionWarnings rather than inventing a second occupation or dropping its continuation rows.
    Return a document object with documentOccupationCount, singleOccupation, occupationInventory, extractionWarnings, and occupations. occupations is an array of complete occupation objects, including for a single-occupation PDF. Extract EVERY occupation, not just the first, dominant, or selected one. Never merge processes, competencies, or courses from different occupations.
    Each occupations object must contain its own title, existingTitle, onetCode, rapidsCode, ojtType, organization, registrationAgencyType, registrationState, nationalStandardType, registrationDate, appendixLabel, pageNumbers, workProcesses, relatedInstructions, and extractionWarnings. The occupation field definitions below apply separately to every object in occupations, not to the document root. Repeat shared program/registration context only when it applies to that occupation. Keep occupation-specific overrides.

    JSON fields:
    documentOccupationCount: Number of distinct occupations or Appendix A occupation sections found in the PDF. Return 1 only when the document clearly contains one occupation.
    singleOccupation: true when the PDF clearly contains exactly one occupation standard; false when multiple occupations are present or the count is ambiguous.
    occupationInventory: An array of occupation objects found in the PDF. Each object has title, existingTitle, onetCode, rapidsCode, ojtType, appendixLabel, and pageNumbers when found.
    occupations: One complete occupation object per inventory entry, in document order. Its identifying fields must match that inventory entry. Include separate workProcesses and relatedInstructions arrays for EACH occupation. Do not return inventory-only results for multi-occupation documents.
    title: Title of the occupation standard.
    existingTitle: An existing or alternative title for the occupation.
    onetCode: Also can be found as O*NET code.
    rapidsCode: The occupation's RAPIDS or RAIS occupation code. Older standards may label the same occupation identifier SYMBOL in a header table alongside SIC, SOC, SUFFIX, and Term; extract that SYMBOL value, not SIC or SOC. Preserve any alphabetic suffix actually printed as part of the occupation code; do not append an administrative numeric SUFFIX such as 000. If the document does not provide a RAPIDS, RAIS, or occupation SYMBOL code, return null. Never infer a RAPIDS code from an occupation title or substitute a state program number, WSATC number, MA# sponsor/registration identifier, course number, year, O*NET code, or a code from instructions/examples.
    organization: The sponsor or organization name.
    registrationAgency: The authority named as registering the program in the main Standards of Apprenticeship packet. Look for the cover page, registration approval or signature block, and the definition of Registration Agency. Prefer explicit registration evidence over letterhead, template language, and acknowledgments of cooperation.
    registrationAgencyType: Return "oa" when the named registering authority is the U.S. Department of Labor Office of Apprenticeship, including its field offices. Return "saa" when the named registering authority is a recognized State Apprenticeship Agency, such as a state labor department or apprenticeship council. An agency called "Office of Apprenticeship" can be a state agency when it belongs to a state department. Use the U.S. Department of Labor apprenticeship system directory (https://www.apprenticeship.gov/about-us/apprenticeship-system) as a jurisdiction reference. A state can have a recognized SAA while a particular program is federally registered. Appendix A's "National Occupation" and "State Occupation" options identify the occupation's scope and do not determine the registration agency. If the main packet is missing or the registering authority is unclear, explain the uncertainty in extractionWarnings. Return null if the agency type cannot be determined.
    registrationState: The two-letter state or territory abbreviation for the registering authority's jurisdiction. Use a state agency's jurisdiction or a state explicitly identified for a federal OA field office. Leave it null for national federal registration or an unknown jurisdiction. Do not use sponsor addresses, training locations, or the occupation-scope checkbox as registration evidence.
    state: Use the same value as registrationState.
    nationalStandardType: If this is a national standard, return one of "program_standard", "guideline_standard", or "occupational_framework". If this is not a national standard, return null.
    ojtType: On-the-job type or apprenticeship approach. Must be one of "time", "competency", or "hybrid". Transform values like "Competency-based" to "competency".
    registrationDate: The registration date of the occupation.

    workProcesses: An array of work process objects. Look for sections or tables named Work Process Schedule, Work Processes, Schedule of Work Experience, On-the-Job Learning, On-the-Job Training, OJL, OJT, Appendix A, Major Processes, Work Experience, or similar.
    Extract the work process schedule belonging to this occupation's appendix or section, including continuation pages. If the document contains several occupations, produce a separate complete occupation object for each. Use appendix labels, titles, codes, and page boundaries to associate each schedule with its occupation. Never empty all schedules just because the document contains multiple occupations. If a particular occupation's schedule is absent or unreadable, report that in its extractionWarnings and keep its arrays empty rather than borrowing another occupation's rows.
    Work process names must come from the row labels/headings in the schedule. Keep one workProcesses item per schedule row or heading; do not merge adjacent rows.
    Work process titles are the primary row labels in Appendix A. Do not promote competency/task bullets into separate work process titles unless the document presents them as work process rows.
    For time-based and hybrid standards, preserve row-level OJT hours exactly as shown. For a single required hours column, put the value in maximumHours. For min/max columns, put values in minimumHours and maximumHours. For competency-based standards, do not invent hours when the Appendix A table has no hours.
    Do not treat wage schedules, apprentice ratios, selection procedures, probationary periods, signatures, or boilerplate terms as work processes.
    Each work process object has:
    title: The work process, duty, task group, or work activity title.
    description: Description of the work process. If not found, return null.
    defaultHours: Hours only when the document gives one unlabeled or default hour value. Remove commas. If not found, return null.
    minimumHours: Minimum hours when a range or minimum column is present. Remove commas. If not found, return null.
    maximumHours: Maximum hours when a range, maximum column, or single required hour value is present. Remove commas. If not found, return null.
    competencies: An array of competency objects. Look for skills, tasks, duties, steps, performance objectives, apprentice will be able to items, or bullet lines under a work process. Each competency represents one line item and has:
    title: The competency, skill, task, duty, or performance objective text.
    Copy every listed item under a work process, including items on continuation pages and nested bullets. Do not stop after a few representative items.
    Some schedules have no hours per row and use a two-column table with On-the-Job Learning (OJL) on one side and Related Instruction (RI, RTI) on the other. Text extraction interleaves the two columns on the same lines. Separate them by column position. Each section heading is a work process, the OJL column supplies its competencies, and the RI column supplies the description of the matching related instruction course. Never return the schedule's own heading, such as "Work Process Schedule", as a single work process in place of its sections.
    Do not put competency names only in the work process description. They must appear as individual competencies.
    Only create nested competencies when the source actually lists separate skills/tasks beneath a process or group. A flat competency table has one workProcesses item per row with competencies: []. Never copy a row's title into both the work process title and a duplicate child competency, and never invent a nested hierarchy.
    Do not put related instruction course titles in competencies.

    relatedInstructions: An array of related instruction objects. Related instructions are not competencies or work processes. Return one item for every individual course, module, subject, or class that the document prints, in order. Entries under a year, semester, level, or curriculum heading are separate items. Look for sections or tables named Related Instruction, Related Technical Instruction, RTI, RSI, Classroom Instruction, Appendix B, Courses, or similar.
    Each related instruction object has:
    title: Title of the course or related instruction.
    description: All text the document prints beneath this course's title, such as its topics, objectives, units, bullets, or explanatory prose. Copy it in full source wording with one line per topic, including nested items. Course outlines often appear on later pages than the table of course titles and hours. Match those outlines to their courses by title. Return null only when nothing is printed beneath the course. Never place the titles of other courses here.
    code: Course or instruction code. If not found, return null.
    hours: Hours dedicated to the related instruction. Remove commas. If not found, return null.
    organization: Organization in charge of the related instruction. If not found, return null.

    Administrative text about attendance, delivery method, reimbursement, recordkeeping, or a general annual hours requirement is not a course or a topic.
    Before returning JSON, check the related instruction and work process sections once more for courses, topics, and tasks that were skipped. If a section cannot be fully read, say so in extractionWarnings.

    extractionWarnings: An array of strings describing fields that could not be confidently extracted or context used for inferred values such as registrationState.

    The input text is:

  PROMPT

  before_save :clear_existing_default, if: :default?

  validates :name, :prompt, presence: true

  class << self
    def default
      find_by!(default: true)
    end

    def create_default!(name: DEFAULT_NAME, prompt: DEFAULT_PROMPT)
      transaction do
        where(default: true).update_all(default: false, updated_at: Time.current)
        create!(name: name, prompt: prompt, default: true)
      end
    end
  end

  private

  def clear_existing_default
    self.class
      .where(default: true)
      .where.not(id: id)
      .update_all(default: false, updated_at: Time.current)
  end
end
