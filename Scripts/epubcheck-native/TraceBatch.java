import com.adobe.epubcheck.tool.EpubChecker;
import java.nio.file.*;
public class TraceBatch {
    public static void main(String[] args) throws Exception {
        Path reports=Path.of(args[1]); int count=0; int errors=0;
        for (String file : Files.readAllLines(Path.of(args[0]))) {
            if (file.isBlank()) continue;
            Path report=reports.resolve(Path.of(file).getFileName().toString()+".json");
            try {
                int code=new EpubChecker().run(new String[]{file,"--json",report.toString(),"--quiet","--locale","en","--maxOfEachMessage","25"});
                System.out.println("CASE "+(++count)+" code="+code+" "+report.getFileName());
            } catch (Throwable e) {errors++; System.err.println("CASE_EXCEPTION "+file+" "+e); e.printStackTrace(); }
        }
        if (errors != 0) System.exit(1);
    }
}
