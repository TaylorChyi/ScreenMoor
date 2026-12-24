package com.uniscrcpy.pura;

import com.uniscrcpy.adapter.harmony.PhoneFiles;
import org.junit.jupiter.api.Test;
import java.io.IOException;
import java.util.List;
import java.util.stream.IntStream;
import static org.junit.jupiter.api.Assertions.*;

class PhoneMcpTest {
    @Test void acceptsOnlyRelativeFoldersAndPlainNames() throws Exception {
        assertEquals(PhoneFiles.ROOT, PhoneMcp.folder(""));
        assertEquals(PhoneFiles.ROOT + "/Download/原件 2", PhoneMcp.folder("Download/原件 2"));
        for (var s : List.of("/absolute","x/../secret","a\\b",".hidden","./abc","A//B","a/b/","~/../","x\n")) {
            assertThrows(IOException.class, () -> PhoneMcp.folder(s));
            assertThrows(IOException.class, () -> PhoneMcp.component(s));
        }
        assertThrows(IOException.class, () -> PhoneMcp.component("a/b"));
        assertThrows(IOException.class, () -> PhoneMcp.component(3));
        assertEquals("合影 1.heic",PhoneMcp.component("合影 1.heic"));
    }

    @Test void pagesMetadataAndLimitsResultSize() throws Exception {
        var items = IntStream.range(1,43).boxed().toList();
        var page = PhoneMcp.page(items,1);
        assertEquals(items.subList(0,40),page.get("items"));
        assertEquals(true,page.get("hasMore"));
        assertEquals(List.of(41,42),PhoneMcp.page(items,2).get("items"));
        assertEquals(false,PhoneMcp.page(items,2).get("hasMore"));
        assertEquals(List.of(),PhoneMcp.page(items,3).get("items"));
        for (var n : List.of(-1, 0, 1.1, 100001, "1"))
            assertThrows(IOException.class, () -> PhoneMcp.page(items,n));
    }

    @Test void mutatingFileOperationsHaveExplicitArguments() throws Exception {
        assertEquals("Download", PhoneMcp.component("Download"));
        assertThrows(IOException.class, () -> PhoneMcp.component("old/apk"));
        assertThrows(IOException.class, () -> PhoneMcp.folder("Download/../other"));
    }
}
